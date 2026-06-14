# TODO.md

## Subscription API for `Storage`

Extend the `Storage` API to support subscriptions.
One should be able to subscribe to a `Block` being modified.
When that `Block` is modified, a hook should execute which will notify the subscriber of the change.
Will use this for declarative UI libraries, like React/SwiftUI/etc.

## Create Method to Trust Peers at Runtime

In a real app one is not going to copy+paste `Ed25519` SSH keys into a config file.
Set up a method for one to trust SSH keys at runtime.
E.g. set up more information in a machine's `Profile` (like name, OS, etc.).
Track untrusted peers in `Discovery` and allow one to trust a peer.

Also it would be good to be able to add these programmatically.
