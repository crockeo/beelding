const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;
const Io = std.Io;

const c = @cImport({
    @cInclude("irohnet.h");
});

pub const Error = std.mem.Allocator.Error || error{
    /// Failed to bind.
    BindError,
    /// Failed to accept a connection.
    AcceptFailed,
    /// Failed to accept a uni directional stream.
    AcceptUniFailed,
    /// Failed to accept a bi directional stream.
    AcceptBiFailed,
    /// Error to connect and establish a uni directional stream.
    ConnectUniError,
    /// Error to connect and establish a bi directional stream.
    ConnectBiError,
    /// Failed to connect.
    ConnectError,
    /// Unable to retrieve endpoint addr.
    AddrError,
    /// Error while sending data.
    SendError,
    /// Error while reading data.
    ReadError,
    /// Timeout elapsed.
    Timeout,
    /// Error while closing.
    CloseError,
    /// Failed to accept an incoming connection.
    /// This occurs before the handshake is even attempted.
    /// Likely not caused by the application or the remote.
    /// The QUIC connection listens on a normal UDP socket
    /// and any reachable network endpoint can send datagrams to it,
    /// solicited or not
    /// It is common to simplify log this error and move on.
    IncomingError,
    /// Unable to find connection for the given EndpointId.
    ConnectionTypeError,
    /// An unexpected error which Iroh returns, but we do not know about in this binding.
    UnexpectedIrohError,
    /// A packet was received which is larger than the provided buffer.
    InsufficientSpace,
};

fn error_from_result_t(result: c.EndpointResult_t) Error!void {
    return switch (result) {
        c.ENDPOINT_RESULT_OK => return,
        c.ENDPOINT_RESULT_BIND_ERROR => Error.BindError,
        c.ENDPOINT_RESULT_ACCEPT_FAILED => Error.AcceptFailed,
        c.ENDPOINT_RESULT_ACCEPT_UNI_FAILED => Error.AcceptUniFailed,
        c.ENDPOINT_RESULT_ACCEPT_BI_FAILED => Error.AcceptBiFailed,
        c.ENDPOINT_RESULT_CONNECT_UNI_ERROR => Error.ConnectUniError,
        c.ENDPOINT_RESULT_CONNECT_BI_ERROR => Error.ConnectBiError,
        c.ENDPOINT_RESULT_CONNECT_ERROR => Error.ConnectError,
        c.ENDPOINT_RESULT_ADDR_ERROR => Error.AddrError,
        c.ENDPOINT_RESULT_SEND_ERROR => Error.SendError,
        c.ENDPOINT_RESULT_READ_ERROR => Error.ReadError,
        c.ENDPOINT_RESULT_TIMEOUT => Error.Timeout,
        c.ENDPOINT_RESULT_CLOSE_ERROR => Error.CloseError,
        c.ENDPOINT_RESULT_CONNECTION_TYPE_ERROR => Error.ConnectionTypeError,
        else => Error.UnexpectedIrohError,
    };
}

const AddrError = std.mem.Allocator.Error || error{
    /// Url was invalid.
    InvalidURL,
    /// SocketAddr was invalid.
    InvalidSocketError,
    /// The endpoint addr was invalid.
    InvalidEndpointAddr,
};

fn addr_error_from_result_t(addr_result: c.AddrResult_t) AddrError!void {
    return switch (addr_result) {
        c.ADDR_RESULT_OK => return,
        c.ADDR_RESULT_INVALID_URL => AddrError.InvalidURL,
        c.ADDR_RESULT_INVALID_SOCKET_ADDR => AddrError.InvalidSocketError,
        c.ADDR_RESULT_INVALID_ENDPOINT_ADDR => AddrError.InvalidEndpointAddr,
        else => AddrError.UnexpectedIrohError,
    };
}

/// A stream that can only be used to send data.
pub const SendStream = struct {
    send: ?*c.SendStream_t,

    pub fn deinit(self: SendStream) void {
        c.send_stream_free(self.send);
    }

    /// Finish the sending on this stream.
    ///
    /// Consumes the send stream, no need to free afterwards.
    pub fn finish(self: SendStream) Error!void {
        try error_from_result_t(c.send_stream_finish(self.send));
    }

    /// Unique stream id.
    pub fn id(self: SendStream) u64 {
        return c.send_stream_id(&self.send);
    }

    /// Send data on the stream.
    ///
    /// Blocks the current thread.
    pub fn write(self: SendStream, data: []const u8) Error!void {
        const slice = c.slice_ref_uint8_t{ .ptr = data.ptr, .len = data.len };
        try error_from_result_t(c.send_stream_write(&self.send, slice));
    }

    /// Send data on the stream, returning an error if the data was not written
    /// before the given timeout.
    ///
    /// Blocks the current thread.
    pub fn write_timeout(self: SendStream, data: []const u8, timeout_ms: u64) Error!void {
        const slice = c.slice_ref_uint8_t{ .ptr = data.ptr, .len = data.len };
        try error_from_result_t(c.send_stream_write_timeout(&self.send, slice, timeout_ms));
    }
};

/// A stream that can only be used to receive data.
pub const RecvStream = struct {
    recv: ?*c.RecvStream_t,

    /// Implicitly calls `stop(0)` on the connection. Must be called before `endpoint_free`.
    pub fn deinit(self: RecvStream) void {
        c.recv_stream_free(self.recv);
    }

    /// Unique stream id.
    pub fn id(self: RecvStream) u64 {
        return c.recv_stream_id(&self.recv);
    }

    /// Receive data on this stream.
    ///
    /// Blocks the current thread. Returns how many bytes were read.
    pub fn read(self: RecvStream, buf: []u8) Error!usize {
        const slice = c.slice_mut_uint8_t{ .ptr = buf.ptr, .len = buf.len };
        const n = c.recv_stream_read(&self.recv, slice);
        if (n < 0) return Error.ReadError;
        return @intCast(n);
    }

    /// Receive data on this stream, returning an error if reading exceeds the given timeout.
    ///
    /// Blocks the current thread. Returns how many bytes were read.
    pub fn read_timeout(self: RecvStream, buf: []u8, timeout_ms: u64) Error!usize {
        const slice = c.slice_mut_uint8_t{ .ptr = buf.ptr, .len = buf.len };
        const n = c.recv_stream_read_timeout(&self.recv, slice, timeout_ms);
        if (n < 0) return Error.ReadError;
        return @intCast(n);
    }

    /// Read the full stream into `buf`, up to `size_limit` bytes.
    ///
    /// Blocks until the stream is fully read or the timeout expires.
    /// Returns the number of bytes read.
    pub fn read_to_end_timeout(self: RecvStream, buf: []u8, size_limit: usize, timeout_ms: u64) Error!usize {
        var vec: c.Vec_uint8_t = undefined;
        try error_from_result_t(c.recv_stream_read_to_end_timeout(&self.recv, &vec, size_limit, timeout_ms));
        defer c.rust_buffer_free(vec);
        if (vec.len > buf.len) {
            return Error.InsufficientSpace;
        }
        @memcpy(buf[0..vec.len], vec.ptr[0..vec.len]);
        return vec.len;
    }
};

pub const BiStream = struct {
    send: SendStream,
    recv: RecvStream,
};

/// An established connection.
pub const Connection = struct {
    handle: ?*c.Connection,

    /// Result must be freed using `connection_free`.
    pub fn init() Connection {
        return .{ .handle = c.connection_default() };
    }

    /// Frees the connection.
    pub fn deinit(self: Connection) void {
        c.connection_free(self.handle);
    }

    /// Accept a bi directional stream on this endpoint.
    ///
    /// Blocks the current thread.
    pub fn accept_bi(self: Connection) Error!BiStream {
        var send: ?*c.SendStream_t = null;
        var recv: ?*c.RecvStream_t = null;
        try error_from_result_t(c.connection_accept_bi(&self.handle, &send, &recv));
        return .{ .send = .{ .send = send }, .recv = .{ .recv = recv } };
    }

    /// Accepts a uni directional stream on this connection.
    ///
    /// Blocks the current thread.
    pub fn accept_uni(self: Connection) Error!RecvStream {
        var recv: ?*c.RecvStream_t = null;
        try error_from_result_t(c.connection_accept_uni(&self.handle, &recv));
        return .{ .recv = recv };
    }

    /// Close a connection
    ///
    /// Consumes the connection, no need to free it afterwards.
    pub fn close(self: Connection) void {
        c.connection_close(self.handle);
    }

    /// Wait for the connection to be closed.
    ///
    /// Blocks the current thread.
    ///
    /// Consumes the connection, no need to free it afterwards.
    pub fn closed(self: Connection) Error!void {
        try error_from_result_t(c.connection_closed(self.handle));
    }

    /// Establish a bi directional connection.
    ///
    /// Blocks the current thread until the connection is established.
    pub fn open_bi(self: Connection) Error!BiStream {
        var send: ?*c.SendStream_t = null;
        var recv: ?*c.RecvStream_t = null;
        try error_from_result_t(c.connection_open_bi(&self.handle, &send, &recv));
        return .{ .send = .{ .send = send }, .recv = .{ .recv = recv } };
    }

    /// Establish a uni directional connection.
    ///
    /// Blocks the current thread until the connection is established.
    pub fn open_uni(self: Connection) Error!SendStream {
        var send: ?*c.SendStream_t = null;
        try error_from_result_t(c.connection_open_uni(&self.handle, &send));
        return .{ .send = send };
    }

    /// Reads a datagram.
    ///
    /// Data must be larger than the available `max_datagram` size.
    ///
    /// Blocks the current thread until a datagram is received.
    pub fn read_datagram(self: Connection, buf: []u8) Error!usize {
        var vec: c.Vec_uint8_t = undefined;
        try error_from_result_t(c.connection_read_datagram(&self.handle, &vec));
        defer c.rust_buffer_free(vec);
        if (vec.len > buf.len) {
            return Error.InsufficientSpace;
        }
        @memcpy(buf[0..vec.len], vec.ptr[0..vec.len]);
        return vec.len;
    }

    /// Reads a datagram, with timeout.
    ///
    /// Will block at most `timeout` milliseconds.
    ///
    /// Data received will not be larger than the available `max_datagram` size.
    ///
    /// Blocks the current thread until a datagram is received or the timeout is expired.
    pub fn read_datagram_timeout(self: Connection, buf: []u8, timeout_ms: u64) Error!usize {
        var vec: c.Vec_uint8_t = undefined;
        try error_from_result_t(c.connection_read_datagram_timeout(&self.handle, &vec, timeout_ms));
        defer c.rust_buffer_free(vec);
        if (vec.len > buf.len) {
            return Error.InsufficientSpace;
        }
        @memcpy(buf[0..vec.len], vec.ptr[0..vec.len]);
        return vec.len;
    }

    /// Send a single datagram (unreliably).
    ///
    /// Data must not be larger than the available `max_datagram` size.
    pub fn write_datagram(self: Connection, slice: []const u8) Error!void {
        try error_from_result_t(c.connection_write_datagram(
            &self.handle,
            .{ .ptr = slice.ptr, .len = slice.len },
        ));
    }

    /// Returns the maximum datagram size. `null` if it is not supported.
    pub fn max_datagram_size(self: Connection) Error!usize {
        return c.connection_max_datagram_size(self.handle);
    }

    /// Returns the ratio of lost packets to sent packets on the selected path.
    /// Returns 0.0 if no path is selected or no packets have been sent.
    pub fn packet_loss(self: Connection) Error!f64 {
        return c.connection_packet_loss(&self.handle);
    }

    /// Estimated roundtrip time for the current connection's selected path in milli seconds.
    /// Returns 0 if no path is selected.
    pub fn rtt(self: Connection) Error!u64 {
        return c.connection_rtt(&self.handle);
    }
};

/// An endpoint that leverages a quic endpoint, backed by a iroh socket.
pub const Endpoint = struct {
    handle: ?*c.Endpoint_t,

    /// Generate a default endpoint.
    ///
    /// Must be freed using `free`.
    pub fn default() Endpoint {
        return .{ .handle = c.endpoint_default() };
    }

    /// Frees the iroh endpoint.
    pub fn free(self: Endpoint) void {
        c.endpoint_free(self.handle);
    }

    /// Accept a new connection on this endpoint.
    ///
    /// Blocks the current thread until a connection is established.
    ///
    /// An [`EndpointResult::IncomingError`] occurring here is likely not caused by the application or remote. The QUIC connection listens on a normal UDP socket and any reachable network endpoint can send datagrams to it, solicited or not.
    /// It is not considered fatal and is common to simply log and ignore.
    pub fn accept(self: Endpoint, expected_alpn: []const u8) Error!Connection {
        var conn: Connection = undefined;
        try error_from_result_t(c.endpoint_accept(
            &self.handle,
            .{ .ptr = expected_alpn.ptr, .len = expected_alpn.len },
            &conn.handle,
        ));
        return conn;
    }

    pub const AcceptAnyResult = struct {
        alpn: []const u8,
        connection: Connection,

        pub fn deinit(self: AcceptAnyResult, allocator: std.mem.Allocator) void {
            allocator.free(self.alpn);
        }
    };

    /// Accept a new connection on this endpoint.
    ///
    /// Does not prespecify the ALPN, and but rather returns it.
    ///
    /// Blocks the current thread until a connection is established.
    ///
    /// An [`EndpointResult::IncomingError`] occurring here is likely not caused by the application or remote. The QUIC connection listens on a normal UDP socket and any reachable network endpoint can send datagrams to it, solicited or not.
    /// It is not considered fatal and is common to simply log and ignore.
    pub fn accept_any(self: Endpoint, allocator: std.mem.Allocator) Error!AcceptAnyResult {
        // TODO: micro-optimization, i bet i could skip the `allocator.dupe`
        // and just return the alpn as a slice view of the Vec_uint8_t directly.
        var alpn: c.Vec_uint8_t = undefined;
        var conn: Connection = undefined;
        try error_from_result_t(c.endpoint_accept_any(&self.handle, &alpn, &conn.handle));
        defer c.rust_buffer_free(alpn);
        return .{
            .alpn = try allocator.dupe(u8, alpn.ptr[0..alpn.len]),
            .connection = conn,
        };
    }

    /// Accept a new connection on this endpoint.
    ///
    /// Does not prespecify the ALPN, and but rather returns it.
    ///
    /// Does not block, the provided callback will be called the next time a new connection is accepted or
    /// when an error occurs.
    /// `ctx` is passed along to the callback, to allow passing context, it must be thread safe as the callback is
    /// called from another thread.
    ///
    /// An [`EndpointResult::IncomingError`] occurring here is likely not caused by the application or remote. The QUIC connection listens on a normal UDP socket and any reachable network endpoint can send datagrams to it, solicited or not.
    /// It is not considered fatal and is common to simply log and ignore.
    pub fn accept_any_cb(self: Endpoint, ctx: *const anyopaque, callback: *const fn (*const anyopaque, ?Error, []const u8, Connection) void) void {
        // NOTE: Intentionally not implemented yet. This is complicated and it's 11:46pm.
        _ = self;
        _ = ctx;
        _ = callback;
        // void
        // endpoint_accept_any_cb (
        //     Endpoint_t * ep,
        //     void const * ctx,
        //     void (*cb)(void const *, EndpointResult_t, Vec_uint8_t, Connection_t *));
        @panic("TODO");
    }

    /// A peer and its addressing information.
    pub const Addr = struct {
        handle: c.EndpointAddr_t,

        pub fn init(id: Ed25519.PublicKey) Addr {
            return .{
                .handle = c.endpoint_addr_new(.{
                    .key = .{ .idx = id.bytes },
                }),
            };
        }

        /// Parses the full endpoint addr string representation.
        pub fn from_string(str: [:0]const u8) AddrError!Addr {
            var out: Addr = undefined;
            try addr_error_from_result_t(c.endpoint_addr_from_string(str.ptr, &out.handle));
            return out;
        }

        pub fn deinit(self: Addr) void {
            c.endpoint_addr_free(self.handle);
        }

        /// Add the given direct addresses to the peer's addr info.
        pub fn add_ip_addrs(self: Addr, allocator: std.mem.Allocator, address: Io.net.IpAddress) void {
            const iroh_address = try ip_address_to_iroh(allocator, address);
            defer c.socket_addr_free(iroh_address);
            try addr_error_from_result_t(c.endpoint_addr_add_ip_addrs(&self.handle, iroh_address));
        }

        /// Add a relay url to the peer's addr info.
        pub fn add_relay_url(self: Addr, url: []const u8) AddrError!void {
            var out: c.Url_t = undefined;
            try addr_error_from_result_t(c.url_from_string(
                .{ .ptr = url.ptr, .len = url.len },
                &out,
            ));
            c.endpoint_addr_add_relay_url(&self.handle, &out);
        }

        /// Formats the given endpoint addr as a string.
        ///
        /// The caller owns the memory, and it must be freed with the same allocator.
        pub fn as_str(self: Addr, allocator: std.mem.Allocator) AddrError![]const u8 {
            const str = c.endpoint_addr_as_str(&self.handle);
            defer c.rust_free_string(str);
            return try allocator.dupe(u8, str[0..std.mem.len(str)]);
        }

        /// Get the nth direct addresses of this peer.
        pub fn ip_addrs_nth(self: Addr, i: usize) Io.net.IpAddress {
            const socket_addr = c.endpoint_addr_ip_addrs_nth(&self.handle, i);
            defer c.socket_addr_free(socket_addr);
            return iroh_to_ip_address(socket_addr);
        }
    };

    /// Get the endpoint dialing information of this iroh endpoint.
    pub fn addr(self: Endpoint) Error!Addr {
        var out: Addr = undefined;
        try error_from_result_t(c.endpoint_addr(&self.handle, &out.handle));
        return out;
    }

    //
    // /** \brief
    //  *  Get the relay url of this peer.
    //  */
    // Url_t * const *
    // endpoint_addr_relay_urls_nth (
    //     EndpointAddr_t const * addr,
    //     size_t i);
    //
    // /** \brief
    //  *  The options to configure relay.
    //  */
    // /** \remark Has the same ABI as `uint8_t` **/
    // #ifdef DOXYGEN
    // typedef
    // #endif
    // enum RelayMode {
    //     /** \brief
    //      *  Relay mode is entirely disabled
    //      */
    //     RELAY_MODE_DISABLED,
    //     /** \brief
    //      *  Default relay map is used.
    //      */
    //     RELAY_MODE_DEFAULT,
    // }
    // #ifndef DOXYGEN
    // ; typedef uint8_t
    // #endif
    // RelayMode_t;
    //
    // /** \brief
    //  *  Configuration for Discovery
    //  */
    // /** \remark Has the same ABI as `uint8_t` **/
    // #ifdef DOXYGEN
    // typedef
    // #endif
    // enum DiscoveryConfig {
    //     /** \brief
    //      *  Use no discovery mechanism. The default.
    //      */
    //     DISCOVERY_CONFIG_NONE,
    //     /** \brief
    //      *  DNS Discovery service.
    //      *
    //      *  Allows for global endpoint discovery. Requires access to the internet to work properly.
    //      */
    //     DISCOVERY_CONFIG_D_N_S,
    //     /** \brief
    //      *  Mdns Discovery service.
    //      *
    //      *  Allows for local endpoint discovery. Discovers other iroh endpoints in your local network
    //      *  If your local network does not have multicast abilities, creating a local swarm discovery service will log an error, but fail silently.
    //      */
    //     DISCOVERY_CONFIG_MDNS,
    //     /** \brief
    //      *  Use both DNS and Mdns Discovery
    //      *  If your local network does not have multicast abilities, creating a local swarm discovery service will log an error, but fail silently.
    //      */
    //     DISCOVERY_CONFIG_ALL,
    // }
    // #ifndef DOXYGEN
    // ; typedef uint8_t
    // #endif
    // DiscoveryConfig_t;
    //
    // /** \brief
    //  *  Same as [`Vec<T>`][`rust::Vec`], but with guaranteed `#[repr(C)]` layout
    //  */
    // typedef struct Vec_Vec_uint8 {
    //     /** <No documentation available> */
    //     Vec_uint8_t * ptr;
    //
    //     /** <No documentation available> */
    //     size_t len;
    //
    //     /** <No documentation available> */
    //     size_t cap;
    // } Vec_Vec_uint8_t;
    //
    // /** \brief
    //  *  A secret key.
    //  */
    // typedef struct SecretKey SecretKey_t;
    //
    // /** \brief
    //  *  Configuration options for the Endpoint.
    //  */
    // typedef struct EndpointConfig {
    //     /** <No documentation available> */
    //     RelayMode_t relay_mode;
    //
    //     /** <No documentation available> */
    //     DiscoveryConfig_t discovery_cfg;
    //
    //     /** <No documentation available> */
    //     Vec_Vec_uint8_t alpn_protocols;
    //
    //     /** <No documentation available> */
    //     SecretKey_t * secret_key;
    // } EndpointConfig_t;
    //
    // /** \brief
    //  *  Represents an IPv4 address, including a port number.
    //  */
    // typedef struct SocketAddrV4 SocketAddrV4_t;
    //
    // /** \brief
    //  *  Represents an IPv6 address, including a port number.
    //  */
    // typedef struct SocketAddrV6 SocketAddrV6_t;
    //
    // /** \brief
    //  *  Attempts to bind the endpoint to the provided IPv4 and IPv6 address.
    //  *
    //  *  If the selected port is already in use, a random port will be used.
    //  *
    //  *  Blocks the current thread.
    //  */
    // EndpointResult_t
    // endpoint_bind (
    //     EndpointConfig_t const * config,
    //     SocketAddrV4_t * ipv4_addr,
    //     SocketAddrV6_t * ipv6_addr,
    //     Endpoint_t * const * out);
    //
    // /** \brief
    //  *  Closes the endpoint.
    //  *
    //  *  It blocks all incoming connections and then waits for all current connections
    //  *  to close gracefully, before shutting down the endpoint.
    //  *
    //  *  Consumes the endpoint, no need to free it afterwards.
    //  */
    // void
    // endpoint_close (
    //     Endpoint_t * ep);
    //
    // /** \brief
    //  *  Add the given ALPN to the list of accepted ALPNs.
    //  */
    // void
    // endpoint_config_add_alpn (
    //     EndpointConfig_t * config,
    //     slice_ref_uint8_t alpn);
    //
    // /** \brief
    //  *  Sets the given secret key to use.
    //  */
    // void
    // endpoint_config_add_secret_key (
    //     EndpointConfig_t * config,
    //     SecretKey_t * secret_key);
    //
    // /** \brief
    //  *  Generate a default endpoint configuration.
    //  *
    //  *  Must be freed using `endpoint_config_free`.
    //  */
    // EndpointConfig_t
    // endpoint_config_default (void);
    //
    // /** \brief
    //  *  Frees the iroh endpoint config.
    //  */
    // void
    // endpoint_config_free (
    //     EndpointConfig_t config);
    //
    // /** \brief
    //  *  Connects to the given endpoint.
    //  *
    //  *  Blocks until the connection is established.
    //  */
    // EndpointResult_t
    // endpoint_connect (
    //     Endpoint_t * const * ep,
    //     slice_ref_uint8_t alpn,
    //     EndpointAddr_t endpoint_addr,
    //     Connection_t * const * out);
    //
    // /** \brief
    //  *  Let the endpoint know that the underlying network conditions might have changed.
    //  *
    //  *  This really only needs to be called on android,
    //  *  Ref https://developer.android.com/training/monitoring-device-state/connectivity-status-type
    //  */
    // void
    // endpoint_network_change (
    //     Endpoint_t * const * ep);
    //
    // /** \brief
    //  *  Returns once the endpoint is online.
    //  *
    //  *  We are considered online if we have a home relay and at least one
    //  *  direct address.
    //  *
    //  *  Will block at most `timeout` milliseconds.
    //  */
    // EndpointResult_t
    // endpoint_online (
    //     Endpoint_t * const * ep,
    //     uint64_t timeout_ms);
    //
};

// typedef struct {
//     uint8_t idx[32];
// } uint8_32_array_t;
//
// /** \brief
//  *  A public key.
//  */
// typedef struct PublicKey {
//     /** <No documentation available> */
//     uint8_32_array_t key;
// } PublicKey_t;
//
// /** \brief
//  *  Represents a valid URL.
//  */
// typedef struct Url Url_t;
//
// /** \brief
//  *  Same as [`Vec<T>`][`rust::Vec`], but with guaranteed `#[repr(C)]` layout
//  */
// typedef struct Vec_Url_ptr {
//     /** <No documentation available> */
//     Url_t * * ptr;
//
//     /** <No documentation available> */
//     size_t len;
//
//     /** <No documentation available> */
//     size_t cap;
// } Vec_Url_ptr_t;
//
// /** \brief
//  *  Represents an IPv4 or IPv6 address, including a port number.
//  */
// typedef struct SocketAddr SocketAddr_t;
//
// /** \brief
//  *  Same as [`Vec<T>`][`rust::Vec`], but with guaranteed `#[repr(C)]` layout
//  */
// typedef struct Vec_SocketAddr_ptr {
//     /** <No documentation available> */
//     SocketAddr_t * * ptr;
//
//     /** <No documentation available> */
//     size_t len;
//
//     /** <No documentation available> */
//     size_t cap;
// } Vec_SocketAddr_ptr_t;
//
// /** \brief
//  *  Enables tracing for iroh.
//  *
//  *  Log level can be controlled using the env variable `IROH_C_LOG`.
//  */
// void
// iroh_enable_tracing (void);
//
// /** \brief
//  *  Returns the public key as a base32 string.
//  *
//  *  Result must be freed using `rust_free_string`
//  */
// char *
// public_key_as_base32 (
//     PublicKey_t const * key);
//
// /** \brief
//  *  Generate a default (invalid) public key.
//  *
//  *  Result must be freed using `public_key_free`.
//  */
// PublicKey_t
// public_key_default (void);
//
// /** \brief
//  *  Free the passed in key.
//  */
// void
// public_key_free (
//     PublicKey_t _key);
//
// /** \brief
//  *  Result of handling key material.
//  */
// /** \remark Has the same ABI as `uint8_t` **/
// #ifdef DOXYGEN
// typedef
// #endif
// enum KeyResult {
//     /** \brief
//      *  Everything is ok.
//      */
//     KEY_RESULT_OK = 0,
//     /** \brief
//      *  Invalid public key material.
//      */
//     KEY_RESULT_INVALID_PUBLIC_KEY,
//     /** \brief
//      *  Invalid secret key material.
//      */
//     KEY_RESULT_INVALID_SECRET_KEY,
// }
// #ifndef DOXYGEN
// ; typedef uint8_t
// #endif
// KeyResult_t;
//
// /** \brief
//  *  Parses the public key from a base32 string.
//  */
// KeyResult_t
// public_key_from_base32 (
//     char const * raw_key,
//     PublicKey_t * out);
//
// /** \brief
//  *  `&'lt mut [T]` but with a guaranteed `#[repr(C)]` layout.
//  *
//  *  # C layout (for some given type T)
//  *
//  *  ```c
//  *  typedef struct {
//  *  // Cannot be NULL
//  *  T * ptr;
//  *  size_t len;
//  *  } slice_T;
//  *  ```
//  *
//  *  # Nullable pointer?
//  *
//  *  If you want to support the above typedef, but where the `ptr` field is
//  *  allowed to be `NULL` (with the contents of `len` then being undefined)
//  *  use the `Option< slice_ptr<_> >` type.
//  */
// typedef struct slice_mut_uint8 {
//     /** \brief
//      *  Pointer to the first element (if any).
//      */
//     uint8_t * ptr;
//
//     /** \brief
//      *  Element count
//      */
//     size_t len;
// } slice_mut_uint8_t;
//
//
// /** \brief
//  *  Allocates a buffer managed by rust, given the initial size.
//  */
// Vec_uint8_t
// rust_buffer_alloc (
//     size_t size);
//
// /** \brief
//  *  Frees the rust buffer.
//  */
// void
// rust_buffer_free (
//     Vec_uint8_t buf);
//
// /** \brief
//  *  Returns the length of the buffer.
//  */
// size_t
// rust_buffer_len (
//     Vec_uint8_t const * buf);
//
// /** \brief
//  *  Frees a Rust-allocated string.
//  */
// void
// rust_free_string (
//     char * string);
//
// /** \brief
//  *  Returns the secret key as a base32 string.
//  *
//  *  Result must be freed using `rust_free_string`
//  */
// char *
// secret_key_as_base32 (
//     SecretKey_t const * key);
//
// /** \brief
//  *  Generate a default secret key.
//  *
//  *  Result must be freed using `secret_key_free`.
//  */
// SecretKey_t *
// secret_key_default (void);
//
// /** \brief
//  *  Free the passed in key.
//  */
// void
// secret_key_free (
//     SecretKey_t * key);
//
// /** \brief
//  *  Parses the secret key from a base32 string.
//  */
// KeyResult_t
// secret_key_from_base32 (
//     char const * raw_key,
//     SecretKey_t * * out);
//
// /** \brief
//  *  Generates a new key with default OS randomness.
//  *
//  *  Result must be freed using `secret_key_free`
//  */
// SecretKey_t *
// secret_key_generate (void);
//
// /** \brief
//  *  The public key for this secret key.
//  *
//  *  Result must be freed using `public_key_free`
//  */
// PublicKey_t
// secret_key_public (
//     SecretKey_t const * key);
//
//
// /** \brief
//  *  Formats the given socket addr as a string
//  *
//  *  Result must be freed with `rust_free_string`
//  */
// char *
// socket_addr_as_str (
//     SocketAddr_t const * addr);
//
// /** <No documentation available> */
// SocketAddr_t *
// socket_addr_default (void);
//
// /** <No documentation available> */
// void
// socket_addr_free (
//     SocketAddr_t * addr);
//
// /** \brief
//  *  Try to parse a url from a string.
//  */
// AddrResult_t
// socket_addr_from_string (
//     char const * input,
//     SocketAddr_t * * out);
//
// /** \brief
//  *  Formats the given socket addr as a string
//  *
//  *  Result must be freed with `rust_free_string`
//  */
// char *
// socket_addr_v4_as_str (
//     SocketAddrV4_t const * addr);
//
// /** <No documentation available> */
// SocketAddrV4_t *
// socket_addr_v4_default (void);
//
// /** <No documentation available> */
// void
// socket_addr_v4_free (
//     SocketAddrV4_t * addr);
//
// /** \brief
//  *  Try to parse a url from a string.
//  */
// AddrResult_t
// socket_addr_v4_from_string (
//     char const * input,
//     SocketAddrV4_t * * out);
//
// /** \brief
//  *  Formats the given socket addr as a string
//  *
//  *  Result must be freed with `rust_free_string`
//  */
// char *
// socket_addr_v6_as_str (
//     SocketAddrV6_t const * addr);
//
// /** <No documentation available> */
// SocketAddrV6_t *
// socket_addr_v6_default (void);
//
// /** <No documentation available> */
// void
// socket_addr_v6_free (
//     SocketAddrV6_t * addr);
//
// /** \brief
//  *  Try to parse a url from a string.
//  */
// AddrResult_t
// socket_addr_v6_from_string (
//     char const * input,
//     SocketAddrV6_t * * out);
//
// /** \brief
//  *  Formats the given url as a string
//  *
//  *  Result must be freed with `rust_free_string`
//  */
// char *
// url_as_str (
//     Url_t const * url);
//
// /** \brief
//  *  Creates an initialized but invalid Url.
//  */
// Url_t *
// url_default (void);
//
// /** \brief
//  *  Try to parse a url from a string.
//  */
// AddrResult_t
// url_from_string (
//     char const * input,
//     Url_t * * out);
//
//
// #ifdef __cplusplus
// } /* extern \"C\" */
// #endif
//
// #endif /* __RUST_IROH_C_FFI__ */

fn ip_address_to_iroh(
    allocator: std.mem.Allocator,
    ip_address: Io.net.IpAddress,
) AddrError!?*c.SocketAddr_t {
    const str = try std.fmt.allocPrintSentinel(allocator, "{}", .{ip_address}, 0);
    defer allocator.free(str);
    var out: ?*c.SocketAddr_t = null;
    try addr_error_from_result_t(c.socket_addr_from_string(str.ptr, &out));
    return out;
}

fn iroh_to_ip_address(ip_address: ?*c.SocketAddr_t) AddrError!Io.net.IpAddress {
    const str = c.socket_addr_as_str(ip_address);
    defer c.rust_free_string(str);
    return Io.net.IpAddress.parseLiteral(str[0..str.mem.len(str)]);
}

test {
    std.testing.refAllDecls(@This());
}
