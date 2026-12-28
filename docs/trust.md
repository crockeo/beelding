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

In general when referring to keys below,
I am referring to specific crypto algorithms:

- Signing keys are [ML-DSA-65](https://en.wikipedia.org/wiki/ML-DSA).

#### User Key

- [ML-DSA](https://en.wikipedia.org/wiki/ML-DSA) key.
- Stored on each device by:
  - Mapping passphrase -> key with [argon2id](https://en.wikipedia.org/wiki/Argon2).
  - Encrypting with [XChaCha-Poly1305](https://en.wikipedia.org/wiki/ChaCha20-Poly1305).

The `User Key` corresponds to a user identity.
It is a public/private key pair, 

#### Archive

There will be a taxonomy of keys, each of which have different functions:

- **User key** -- A randomly generated key pair which corresponds to a user identity.
  This is stored on each user's devices in an encrypted format,
  behind a passphrase that a user selects.
  The user key is used to:
  - Certify that a device belongs to a user, in combination with that device's key.
  - Certify that a user is allowed to read or write to a space, in combination with that space's key.

- **Device key** -- A randomly generated key pair which corresponds to a device's identity.
  The device stores the public/private key pair,
  as well as a certificate of the public key, signed by the user's private key.
  Device keys are used to sign `Block`s as they are written,
  to validate that the data comes from a trusted source.

- **Space key** -- A randomly generated key pair which corresponds to and encrypts a "`Space`."
  A `Space` is a logical grouping of one or more `Block`s.
  A space key encrypts each `Block` within the space,
  such that only people who have access to a `Space` key are able to read it.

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
