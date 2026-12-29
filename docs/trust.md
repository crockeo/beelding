# Trust

## Overview

Right now `beelding` works by:

- Loading a public/private ed25519 key pair for the current `Node`.
- Trusting a list of public ed25519 keys ahead of time.

This implies:

- You have to know enough about computers to know what the hell that means.
- You trust another `Node` completely. You can see and edit all of each others' data.

I want `beelding` to support a couple of other scenarios:

- Managing trust at runtime, without knowing about cryptography.
  - Let people use a self-hosted server, or 3rd party service, to configure trust between nodes.
  - Log in with username + password + randomly generated secret.
  - Use that login credential to securely distributed trusted node lists to each of your nodes.

- Partial sharing of data between programs.
  - Imagine [the daemon](../src/daemon/main.zig) running, syncing all data.
  - Your budgeting, calendar, and todo apps should not have access to each others' data.
  - It should be impossible for any app to pretend to be another app, save for by stealing a private key.

- Partial sharing of data between users.
  - Imagine sharing a household supplies budget with roommates.
  - You have many other budgets which you want to keep private, but this one budget should be shared.
  - Similarly, it should be impossible to have a user pretend to be another user.

## Approach

### Keys

High-level overview of all the different keys in `beelding`,
and how they are used.

#### User Key

User key [ML-DSA-65](https://en.wikipedia.org/wiki/ML-DSA) used for signing.
Stored encrypted at rest behind a passphrase.
Passphrase goes through [argon2id](https://en.wikipedia.org/wiki/Argon2)
to create a key.
Key decrypts/encrypts user key using [XChaCha-Poly1305](https://en.wikipedia.org/wiki/ChaCha20-Poly1305).

User key signs:

- Device key
- Share attestations

#### Device Key

The device key is an [ed25519](https://en.wikipedia.org/wiki/EdDSA) key.
Note that I'm choosing ed25519 over ML-DSA because there is currently no known attack on ed25519,
and you can't do "capture and decrypt" attacks for signatures,
because they only matter at the time of request.
Device keys can be rotated easily as well, so it can be swapped out later for PQC.

Device keys sign:

- Device-to-device discovery.
- Connection handshakes.
- Each `Block`.
- Maybe: metadata about the device (like name), so you can tell who wrote what when.

Used to validate that the devices you're talking to are the ones you trust,
and that you only send data to those trusted devices.

#### Space Key

Each `Block` belongs to a `Space`.
Each `Space` is encrypted by a space key.
Space keys are symmetric 256-bit keys using
[XChaCha20Poly1305](https://en.wikipedia.org/wiki/ChaCha20-Poly1305).

#### Transmission Encryption

Wire transmission works over MlKem768x25519 symmetric key exchange
(dual [ML-KEM](https://en.wikipedia.org/wiki/ML-KEM)
+ [x25519](https://en.wikipedia.org/wiki/Curve25519)).
Nothing special to say here, this is pretty vanilla.

Separate category because there will be no long-lived keys here.

### Flows

#### Creating a Node (Fresh)



#### Creating a Node (>=2nd device)



#### Sharing

Sharing operates on the granularity of a `Space`.
There are `Share`s which state "`User` X has access to `Space` Y."
These are in the form:

```zig
const Share = struct {
    receiving_user: PublicKey,
    space_id: UUID,
    signature: [64]u8,
};
```

A share is valid so long as the signature is valid according to a trusted `User`.

#### Archive

### User

User key identifies a given user.
User key certifies that a list of devices belongs to that user. Sign the bytes of the device list.

First level of user-to-user sharing looks like:

User A trusts the public key of User B's key (unidirectional)
User A can then choose a subset of User B's devices to allow syncs from.
Can also just include "all devices," which is automatically updated
when User B updates their device list.

### Node

Each Node (e.g. a laptop, desktop, phone) each get a key associated with them.
They have one single key, even across mutliple `beelding` instances.

> NOTE: I'm imagining "instances" here to mean different "apps,"
> but could someone reasonably want to have 2 difference Nodes on one machine?

Node keys are announced during discovery,
and each block is signed with the private key of each node during sync
so the counterparty knows that they're only getting legitimate data.

> NOTE: Later this should be encrypted, which means some key exchange stuff.

### Space

A collection of Blocks is a Space.
A Space is really just namespace of Blocks.
Each Space gets a key and each Block inside of a Space is encrypted with that key.
Apps and users can distribute Space keys around to limit access to kinds of data based on the caller.
Space keys should be able to be nested, so (for example) you can have:

- A general Space key for your budget
- A specific Space key for a shared budget

> NOTE: Shouldn't it be the case, then, that it shouldn't be "nested,"
> but rather everything should be encrypted under some Space key,
> but not every key should be shared?
