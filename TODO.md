# TODO.md

## Finish Sync

Implementing new sync algorithm in [sync.zig](./src/library/sync.zig).

- Implement `Io.Reader` and `Io.Writer` for secure channel
  using the shared secret we have set up.
  Use this inside of `Handshake` and future steps.

- Make the handshake send over user public key, and the trusted device list.
  Use this to update the `TrustStore` in cases here it is valid.

- Send over `Block`s. I can probably copy much of what's in
  [Sync.zig](https://github.com/crockeo/beelding/blob/main/src/library/Sync.zig).

## Migrate to Concrete Implementations

Until I have a need for multiple backends, just make things use a single canonical implementation.
This will make things much easier! And then I can derive the shared interface later(tm)

## Archive

Old TODOs from prior version.

### Subscription API for `Storage`

Extend the `Storage` API to support subscriptions.
One should be able to subscribe to a `Block` being modified.
When that `Block` is modified, a hook should execute which will notify the subscriber of the change.
Will use this for declarative UI libraries, like React/SwiftUI/etc.

### Create `Block` Merge Hook

I'm planning on just doing last-write-wins synchronization,
so the `Block` that has the latest modification time will always be saved.
Some applications will benefit from being able to merge together blocks
using application-level information.

### Standardize Language Around Machines/Nodes

What it says on the tin!
Read through the codebase and make sure that we use the same language
across the entire codebase to refer to the concept of a single machine.
