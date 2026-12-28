# Comments on trust.md

AI-written comments on [trust.md](./trust.md), as of 2026-12-27.
Line numbers refer to that version.

## Summary

The overall shape is right: users vouch for devices, blocks live in spaces, and a server makes setup easy.
The main problem is that the trust server still has authority in places where it should only deliver messages.

I'd state the guarantee near the top of the doc, because most other choices follow from it:

> A malicious trust server can withhold or delay updates, and see who talks to whom.
> It can never read data or add trust.

The changes I think matter most:

1. Users sign trust statements. The server only stores and delivers them.
2. The server never sees the user's private key or generated secret.
3. Blocks are signed once, by the device that wrote them.
4. Each space has a signed member list, separate from its key.
5. Each app has its own key, known only to the local daemon.

## The model I'd aim for

| Thing | Held by | What it does |
|---|---|---|
| User key | The user, stored locked on the server | Signs the device list. Its public half is the user's identity |
| Device key | One node | Identifies the node, signs blocks it writes, opens space keys locked for it |
| App key | One app on one machine | Identifies the app to the local daemon |
| Space key | Every device of every member | Encrypts and decrypts the blocks in one space |
| Device list | Anyone | Says which devices belong to a user. Signed by the user key |
| Member list | Anyone in the space | Says which users belong to a space. Signed by a device of the space's owner |

The device key is really two keys, one for signing and one for encryption.
The device list should contain both public halves.

Space keys control who can read. Signed lists control who is allowed.
A space key can't prove permission: every member holds the same one, and a removed member still has the old one.

## Trust server

### User-to-user trust (lines 62-63)

If the server's signature is what makes two users trust each other, a rogue server can invent that trust.
Each user should sign their own statement, and the server should pass it along.

This section also describes mutual agreement, while line 79 describes trust in one direction.
I'd keep the one-directional version. Two people trusting each other is then just two statements.

### Logging in (lines 65-66)

"Pass in a key that demonstrates they are the user" could be read as sending the key to the server.
The doc should say where the user's private key lives and who can unlock it. I'd suggest:

1. The server stores the user key, locked with the password and generated secret together.
2. The new device proves it may log in using a value derived from them, never the password or secret themselves.
3. The server sends back the locked user key and the current device list.
4. The device unlocks the user key locally, adds itself to the device list and signs the new version.
5. The device forgets the user key, so a stolen device can't enroll others.
6. Existing devices check the signature, then send the new device its locked space keys.

The generated secret is essential. With only a password, a rogue server could guess offline against its locked copy.

### Server federation (lines 46-50)

I'd leave this out for now. It's the largest piece of work in the doc, and none of the three scenarios needs it.
An address like `user@server` says where to find someone without servers trusting each other.

If every statement is signed by a user, the server's own key also matters much less.
It only needs to show that you reached the right server, which TLS can do.

### NOTE: should this be trust + sync? (line 40)

One server can do both, because neither job requires trusting it.
Storing data safely depends on signed and encrypted blocks, though, so I'd start with trust only.

### NOTE: is there something in the "fractal" idea? (line 52)

Yes. Device lists and member lists are small signed records that need to reach every node, much like blocks.

They can't use last-write-wins, though.
Each needs a signature check and a version number, so that an old list can't replace a newer one.
Two devices could also create the same version at once. The server can refuse the second, but nodes syncing directly need a rule for it.

## Users

### Choosing a subset of devices (lines 70 and 80)

I'd cut this. The allowed devices can pass the data on to the others, so it offers little protection.
It also means revisiting your choices whenever the other person changes devices.
Line 70 is also an unfinished sentence.

### What trusting a user means (line 79)

Trusting a user should grant nothing by itself.
It should mean "I've verified that this key is my roommate's." Access then comes from adding them to a space.
This keeps one shared budget from affecting your private ones.

## Nodes

### One key per machine (line 87)

This conflicts with line 25, which says no app can pretend to be another.
If every app shares the node's key, any of them can impersonate the others.
`Profile.trusts` also accepts the node's own key, so today an app using it gets everything.

I'd give each app its own key, registered with the local daemon along with the spaces it may use.
These keys don't belong in the device list, because other machines don't need to know about them.
The daemon would sign and encrypt blocks on the app's behalf.

One limit is worth writing down: apps running as the same OS user may be able to read each other's key files.
Preventing that takes separate OS users, sandboxing or a system keychain.

### Signing blocks "during sync" (line 93)

Blocks should be signed when they're written, and that signature should stay with them.
If the sending node signs instead, a block that travels A → B → C only proves to C that B sent it.
B could have changed it.

The signature should cover the space, block ID, author, modified time and encrypted contents.
Including the space stops someone from replaying a block into a different one.

### NOTE: later this should be encrypted (line 96)

There are two kinds of encryption here, and the doc needs both:

- **Connection encryption** hides traffic from the network. The budgeting app needs this first.
- **Space encryption** hides data from the machines that store or forward it. A third-party server needs this.

### NOTE: two nodes on one machine? (line 89)

Yes, that's reasonable. Tie the key to the node rather than the machine.

## Spaces

### NOTE: should keys be nested? (lines 104-111)

The note is right: keep spaces flat, with each block in exactly one.
"My budget" and "household budget" are two spaces, and the app shows them together.

There are two costs:

- Sharing an existing budget means copying its blocks into a new space.
- A link from one space to another may point to something the other person can't see.

### Who may write

The doc covers who can read a space, but not who can write to it.
That's the job of the member list. If you want read-only members, it needs roles from the start.

### How sharing works

1. You and your roommate exchange public user keys, and verify them in person or with a short code.
2. Your device adds your roommate to the space's member list and signs the new version.
3. It fetches your roommate's device list and checks that their user key signed it.
4. It locks a copy of the space key for each device on that list.
5. The server delivers the member list, your device list and the locked keys.

Your roommate's device then follows the signatures:

> member list → your laptop → your device list → your user key → the key they verified

It must also know that you own the space.
Building the owner's public user key into the space's ID would do that.

Each block gets a similar check: its author must be on the device list of someone on the member list.

## What's missing

- **First contact.** The server could swap in its own key when two people first connect. They need to scan a QR code or compare a short code.
- **Lost devices.** The user key signs a device list without the lost device. Every space it could read then needs a new key.
- **Removed members.** The space needs a new member list and a new key. They keep whatever they already had.
- **Recovery.** If you lose your secret and all your devices, is the data gone? I'd say yes, with a printed recovery code. A reset that the server can do alone would break the guarantee.
- **Losing your only device.** Your secret recovers the user key, but not the space keys, because other devices supply those. Keeping a copy of each space key locked for the user key would fix this.
- **Visible metadata.** A server that stores blocks can still see their sizes and timing, which spaces exist, and who belongs to them.

## Effects on the current code

- **Block identity** should become `(space, id)`. Otherwise a member of a shared space could overwrite one of your private blocks by reusing its ID.
- **Sync positions** should be kept per peer and space. Otherwise someone who joins a space later would never receive its older blocks. See `position_key` in `src/library/Sync.zig`.
- **Conflict resolution** can't compare plain contents, because a server can't see them. `Block.supersedes` in `src/library/interfaces/Storage.zig` would compare the encrypted form instead.
- **Signed blocks** must be stored and forwarded exactly as received, or their signatures stop matching.

## Suggested order

1. Spaces and per-app access, set in config
2. Connection encryption
3. User keys and signed device lists, managed by hand or with Nix
4. Member lists, plus signed and encrypted blocks
5. Trust server and login
6. Data sync through the server
7. Server federation, if it's ever needed

Spaces come first because they change the block format and database key.
That's much easier before the budgeting app holds real data.

## Open questions

1. Is the guarantee in the summary the one you want?
2. Do you need read-only members?
3. Is losing the data acceptable if you lose your secret, recovery code and all your devices?
4. Who may change a member list? Any of the owner's devices is convenient, but a stolen laptop could then share your spaces until you revoke it.
5. How should nodes treat old-looking edits from a removed member? They could be genuine edits that arrived late, or backdated ones. I don't have a good answer yet.
