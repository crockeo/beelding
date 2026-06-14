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

## Create `Block` Merge Hook

I'm planning on just doing last-write-wins synchronization,
so the `Block` that has the latest modification time will always be saved.
Some applications will benefit from being able to merge together blocks
using application-level information.

## Set Up Transport-Level Encryption

I've just realized that the current scheme is really vulnerable to MITM attacks!
We only validate that our peers are who we believe at the beginning of each transaction.
Imagine:

```
A <-> B <-> C
```

`A` wants to talk to `C`.
`B` is in the middle, and forwarding traffic back and forth between `A` and `C`.
For the initial `Ed25519` exchange, `B` forwards traffic as-is.
After the initial exchange `B` can monitor the unencrypted channel
and modify the `Block`s that stream back and forth.

I don't know enough about cryptography to know exactly what I need to do,
but I imagine we need to combine both:

- Signing to validate that a peer is who we think they are.
- Encryption (using a key generated during our signing exchange?) to transport `Block`s.

## Standardize Language Around Machines/Nodes

What it says on the tin!
Read through the codebase and make sure that we use the same language
across the entire codebase to refer to the concept of a single machine.
