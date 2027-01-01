#import "WQMWiFiShareSession.h"
#import "WQAccess.h"
#import "WQMLanguageManager.h"
#import <Network/Network.h>
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <sys/stat.h>
#import <unistd.h>

static const NSUInteger WQMShareHeaderLimit = 8192;
static const uint32_t WQMShareChunkSize = 65536;
static const NSUInteger WQMShareConnectionLimit = 3;

@interface WQMSharePeer : NSObject
@property (nonatomic, strong) nw_connection_t connection;
@property (nonatomic, strong) NSMutableData *request;
@property (nonatomic, strong) dispatch_source_t timeout;
@property (nonatomic) off_t offset;
@end

@implementation WQMSharePeer
@end

static NSString *WQMShareAddressForInterface(const char *name)
{
    if (!name) return nil;
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return nil;
    NSString *address = nil;
    for (struct ifaddrs *item = interfaces; item; item = item->ifa_next) {
        if (!item->ifa_addr || strcmp(name, item->ifa_name) || !(item->ifa_flags & IFF_UP)) continue;
        char buffer[INET6_ADDRSTRLEN];
        int family = item->ifa_addr->sa_family;
        const void *bytes = NULL;
        if (family == AF_INET) {
            const struct sockaddr_in *ipv4 = (const struct sockaddr_in *)item->ifa_addr;
            if (ipv4->sin_addr.s_addr != INADDR_ANY) bytes = &ipv4->sin_addr;
        } else if (family == AF_INET6 && !address) {
            const struct sockaddr_in6 *ipv6 = (const struct sockaddr_in6 *)item->ifa_addr;
            if (!IN6_IS_ADDR_LINKLOCAL(&ipv6->sin6_addr) && !IN6_IS_ADDR_UNSPECIFIED(&ipv6->sin6_addr)) bytes = &ipv6->sin6_addr;
        }
        if (bytes && inet_ntop(family, bytes, buffer, sizeof(buffer))) {
            address = @(buffer);
            if (family == AF_INET) break;
        }
    }
    freeifaddrs(interfaces);
    return address;
}

@implementation WQMWiFiShareSession {
    NSURL *_file;
    dispatch_queue_t _queue;
    nw_path_monitor_t _monitor;
    nw_listener_t _listener;
    NSMutableSet<WQMSharePeer *> *_peers;
    void (^_update)(NSURL *, NSString *);
    NSString *_address;
    NSString *_route;
    int _fileFD;
    off_t _size;
    BOOL _stopped;
    BOOL _fileParentGrantBorrowed;
    BOOL _fileGrantBorrowed;
    BOOL _fileScopeStarted;
}

- (instancetype)initWithFile:(NSURL *)file
{
    self = [super init];
    if (self) {
        _file = file;
        _fileFD = -1;
        _queue = dispatch_queue_create("mumu.wqmanager.wifi-share", DISPATCH_QUEUE_SERIAL);
        _peers = [NSMutableSet new];
        _route = [@"/" stringByAppendingString:NSUUID.UUID.UUIDString.lowercaseString];
    }
    return self;
}

- (void)dealloc
{
    if (_monitor) nw_path_monitor_cancel(_monitor);
    if (_listener) nw_listener_cancel(_listener);
    for (WQMSharePeer *peer in _peers) {
        dispatch_source_cancel(peer.timeout);
        nw_connection_cancel(peer.connection);
    }
    if (_fileFD >= 0) close(_fileFD);
    if (_fileParentGrantBorrowed) wq_grant_release(_file.URLByDeletingLastPathComponent.path);
    if (_fileGrantBorrowed) wq_grant_release(_file.path);
    if (_fileScopeStarted) [_file stopAccessingSecurityScopedResource];
}

- (void)startWithUpdate:(void (^)(NSURL *, NSString *))update
{
    dispatch_async(_queue, ^{
        if (self->_stopped || self->_update) return;
        self->_update = [update copy];
        self->_fileScopeStarted = [self->_file startAccessingSecurityScopedResource];
        NSString *parent = self->_file.URLByDeletingLastPathComponent.path;
        self->_fileParentGrantBorrowed = parent.length && wq_grant_acquire(parent);
        self->_fileGrantBorrowed = wq_grant_acquire(self->_file.path);
        if ((!self->_fileParentGrantBorrowed || !self->_fileGrantBorrowed) && !self->_fileScopeStarted) {
            [self finish:WQML(@"WIFI_FILE_ERROR", @"无法读取选中的文件。")];
            return;
        }
        self->_fileFD = open(self->_file.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        struct stat st = {0};
        if (self->_fileFD < 0 || fstat(self->_fileFD, &st) != 0 || !S_ISREG(st.st_mode)) {
            [self finish:WQML(@"WIFI_FILE_ERROR", @"无法读取选中的文件。")];
            return;
        }
        self->_size = st.st_size;
        [self monitorWiFi];
    });
}

- (void)monitorWiFi
{
    _monitor = nw_path_monitor_create_with_type(nw_interface_type_wifi);
    nw_path_monitor_set_queue(_monitor, _queue);
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_update_handler(_monitor, ^(nw_path_t path) {
        [weakSelf updateWiFiPath:path];
    });
    nw_path_monitor_start(_monitor);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), _queue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && !self->_stopped && !self->_address) {
            [self finish:WQML(@"WIFI_NETWORK_ERROR", @"请连接 Wi‑Fi 后再开始分享。")];
        }
    });
}

- (void)updateWiFiPath:(nw_path_t)path
{
    if (_stopped) return;
    __block NSString *address = nil;
    __block nw_interface_t selected = nil;
    if (nw_path_get_status(path) == nw_path_status_satisfied) {
        nw_path_enumerate_interfaces(path, ^bool(nw_interface_t interface) {
            if (nw_interface_get_type(interface) != nw_interface_type_wifi) return true;
            address = WQMShareAddressForInterface(nw_interface_get_name(interface));
            if (!address) return true;
            selected = interface;
            return false;
        });
    }
    if (_address && (!address || ![_address isEqualToString:address])) {
        [self finish:WQML(@"WIFI_NETWORK_CHANGED", @"Wi‑Fi 已切换或断开，分享已停止。")];
    } else if (!_address && address) {
        [self listenOnAddress:address interface:selected];
    }
}

- (void)listenOnAddress:(NSString *)address interface:(nw_interface_t)interface
{
    _address = address;
    nw_parameters_t parameters = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    if (interface) nw_parameters_require_interface(parameters, interface);
    nw_parameters_set_local_endpoint(parameters, nw_endpoint_create_host(address.UTF8String, "0"));
    _listener = nw_listener_create(parameters);
    NSString *listenError = WQML(@"WIFI_LISTEN_ERROR", @"启动分享失败。请检查 Wi‑Fi 与本地网络权限，再重新发起分享。");
    if (!_listener) {
        [self finish:listenError];
        return;
    }
    nw_listener_set_queue(_listener, _queue);
    __weak typeof(self) weakSelf = self;
    nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t connection) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self) [self acceptConnection:connection];
        else nw_connection_cancel(connection);
    });
    nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, __unused nw_error_t error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || self->_stopped) return;
        if (state == nw_listener_state_ready) {
            NSString *host = [address containsString:@":"] ? [NSString stringWithFormat:@"[%@]", address] : address;
            unsigned port = nw_listener_get_port(self->_listener);
            if (!port) {
                [self finish:listenError];
                return;
            }
            NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://%@:%u%@", host, port, self->_route]];
            if (!url) {
                [self finish:listenError];
                return;
            }
            [self postLink:url message:nil];
        } else if (state == nw_listener_state_failed || state == nw_listener_state_cancelled) {
            [self finish:listenError];
        }
    });
    nw_listener_start(_listener);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), _queue, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self && !self->_stopped && !nw_listener_get_port(self->_listener)) [self finish:listenError];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * 60 * NSEC_PER_SEC), _queue, ^{
        [weakSelf finish:WQML(@"WIFI_EXPIRED", @"分享已到期。")];
    });
}

- (void)postLink:(NSURL *)link message:(NSString *)message
{
    void (^update)(NSURL *, NSString *) = _update;
    if (update) dispatch_async(dispatch_get_main_queue(), ^{ update(link, message); });
}

- (void)finish:(NSString *)message
{
    if (_stopped) return;
    _stopped = YES;
    if (_monitor) nw_path_monitor_cancel(_monitor);
    _monitor = nil;
    if (_listener) nw_listener_cancel(_listener);
    _listener = nil;
    for (WQMSharePeer *peer in _peers.allObjects) [self closePeer:peer];
    if (_fileFD >= 0) close(_fileFD);
    _fileFD = -1;
    if (_fileParentGrantBorrowed) {
        wq_grant_release(_file.URLByDeletingLastPathComponent.path);
        _fileParentGrantBorrowed = NO;
    }
    if (_fileGrantBorrowed) {
        wq_grant_release(_file.path);
        _fileGrantBorrowed = NO;
    }
    if (_fileScopeStarted) {
        [_file stopAccessingSecurityScopedResource];
        _fileScopeStarted = NO;
    }
    if (message) [self postLink:nil message:message];
    _update = nil;
}

- (void)stop
{
    dispatch_sync(_queue, ^{ [self finish:nil]; });
}

- (void)acceptConnection:(nw_connection_t)connection
{
    if (_stopped || _peers.count >= WQMShareConnectionLimit) {
        nw_connection_cancel(connection);
        return;
    }
    WQMSharePeer *peer = [WQMSharePeer new];
    peer.connection = connection;
    peer.request = [NSMutableData new];
    peer.timeout = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    [_peers addObject:peer];
    __weak typeof(self) weakSelf = self;
    __weak WQMSharePeer *weakPeer = peer;
    dispatch_source_set_event_handler(peer.timeout, ^{ [weakSelf closePeer:weakPeer]; });
    [self refreshTimeoutForPeer:peer];
    dispatch_activate(peer.timeout);
    nw_connection_set_queue(connection, _queue);
    nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, __unused nw_error_t error) {
        WQMSharePeer *client = weakPeer;
        if (!client) return;
        if (state == nw_connection_state_ready) [weakSelf readRequestForPeer:client];
        if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) [weakSelf closePeer:client];
    });
    nw_connection_start(connection);
}

- (void)refreshTimeoutForPeer:(WQMSharePeer *)peer
{
    dispatch_source_set_timer(peer.timeout, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
}

- (void)closePeer:(WQMSharePeer *)peer
{
    if (!peer || ![_peers containsObject:peer]) return;
    [_peers removeObject:peer];
    dispatch_source_cancel(peer.timeout);
    nw_connection_cancel(peer.connection);
}

- (void)readRequestForPeer:(WQMSharePeer *)peer
{
    __weak typeof(self) weakSelf = self;
    __weak WQMSharePeer *weakPeer = peer;
    nw_connection_receive(peer.connection, 1, (uint32_t)(WQMShareHeaderLimit - peer.request.length),
        ^(dispatch_data_t content, __unused nw_content_context_t context, bool complete, nw_error_t error) {
        __strong typeof(weakSelf) self = weakSelf;
        WQMSharePeer *client = weakPeer;
        if (!self || !client || ![self->_peers containsObject:client]) return;
        if (error) { [self closePeer:client]; return; }
        if (content) dispatch_data_apply(content, ^bool(__unused dispatch_data_t region, __unused size_t offset, const void *bytes, size_t size) {
            [client.request appendBytes:bytes length:size];
            return true;
        });
        NSData *terminator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
        NSRange end = [client.request rangeOfData:terminator options:0 range:NSMakeRange(0, client.request.length)];
        if (end.location != NSNotFound) {
            [self replyToPeer:client];
        } else if (complete || client.request.length >= WQMShareHeaderLimit) {
            [self closePeer:client];
        } else {
            // The timer stays fixed while receiving request headers.
            [self readRequestForPeer:client];
        }
    });
}

- (void)replyToPeer:(WQMSharePeer *)peer
{
    NSData *newline = [@"\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange end = [peer.request rangeOfData:newline options:0 range:NSMakeRange(0, peer.request.length)];
    NSString *line = [[NSString alloc] initWithBytes:peer.request.bytes length:end.location encoding:NSASCIIStringEncoding];
    peer.request = nil;
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    BOOL valid = parts.count == 3 && ([parts[2] isEqualToString:@"HTTP/1.1"] || [parts[2] isEqualToString:@"HTTP/1.0"]);
    BOOL head = valid && [parts[0] isEqualToString:@"HEAD"];
    BOOL get = valid && [parts[0] isEqualToString:@"GET"];
    if (!valid || ![parts[1] isEqualToString:_route] || (!get && !head)) {
        [self sendHeader:@"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                  toPeer:peer withBody:NO];
        return;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    NSString *name = [_file.lastPathComponent stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"download";
    NSString *header = [NSString stringWithFormat:
        @"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
         "Content-Disposition: attachment; filename=\"download\"; filename*=UTF-8''%@\r\n"
         "Content-Length: %lld\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",
        name, (long long)_size];
    [self sendHeader:header toPeer:peer withBody:get && _size > 0];
}

- (void)sendHeader:(NSString *)header toPeer:(WQMSharePeer *)peer withBody:(BOOL)sendBody
{
    NSData *bytes = [header dataUsingEncoding:NSASCIIStringEncoding];
    dispatch_data_t data = dispatch_data_create(bytes.bytes, bytes.length, _queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    [self sendData:data toPeer:peer last:!sendBody];
}

- (void)sendData:(dispatch_data_t)data toPeer:(WQMSharePeer *)peer last:(BOOL)last
{
    [self refreshTimeoutForPeer:peer];
    __weak typeof(self) weakSelf = self;
    __weak WQMSharePeer *weakPeer = peer;
    nw_connection_send(peer.connection, data, last ? NW_CONNECTION_FINAL_MESSAGE_CONTEXT : NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT,
        true, ^(nw_error_t error) {
        __strong typeof(weakSelf) self = weakSelf;
        WQMSharePeer *client = weakPeer;
        if (!self || !client || ![self->_peers containsObject:client]) return;
        if (error || last) [self closePeer:client];
        else [self sendFileChunkToPeer:client];
    });
}

- (void)sendFileChunkToPeer:(WQMSharePeer *)peer
{
    size_t count = (size_t)MIN((off_t)WQMShareChunkSize, _size - peer.offset);
    void *buffer = malloc(count);
    if (!buffer) { [self closePeer:peer]; return; }
    ssize_t read;
    do { read = pread(_fileFD, buffer, count, peer.offset); } while (read < 0 && errno == EINTR);
    if (read <= 0) {
        free(buffer);
        [self closePeer:peer];
        return;
    }
    peer.offset += read;
    dispatch_data_t data = dispatch_data_create(buffer, (size_t)read, _queue, DISPATCH_DATA_DESTRUCTOR_FREE);
    [self sendData:data toPeer:peer last:peer.offset == _size];
}

@end
