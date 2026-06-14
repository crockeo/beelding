/// The port that the discovery server (`discovery.zig`) binds to and broadcasts to.
/// Chosen by selecting a random integer in the range `(1024, 65535]`.
/// Even if this clashes with another service (unlikely!),
/// we pass along a long, random header (`discovery.zig::MAGIC_BYTES`).
pub const DISCOVERY_PORT = 45171;

/// The port that the sync server (`sync.zig`) binds to and dials.
pub const SYNC_PORT = 47459;
