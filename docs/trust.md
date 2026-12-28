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

### Trust Server

`beelding` has special "trust server" deployment.
Not actually a data deployment, but just a server
that allows one to coordinate trust between users.

> NOTE: Should this be trust + sync? We'll see!

Each server has a valid keyset at a given point in time.
These keys are used to sign things that the server says/does
so that it's confirmed to be the server you trust.

Each server can trust a set of other server keys at a given time.
Servers can then sync with each other to chatter about
which users are available on which servers,
what their home server is,
and how to traverse the network to get to a server which manages a user.

> NOTE: This feels like a sort of "fractal" deployment of `beelding` itself.
> Each of these servers will just be sending data back and forth
> using a scheme not unlike how `beelding already works.`
> Is there something there?

Servers are chiefly responsible for distributing trust information:

- Which users trust which other users.
- Which devices a user trusts.

User-to-user = some sort of process where two people can say "I want to trust this other user,"
and if they both agree, then the remote server signs that fact and presents it to both parties.

User-to-device = user can pass in a key that demonstrates that they are the user they say they are,
and then the server can give them the public keys of each of their devices which trust each other.

User-to-user-to-device = combination of these two, where you should also be able to see the device list
for other users you trust.
You can select a subset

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
