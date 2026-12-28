# Comments on trust.md

AI-written comments on [trust.md](./trust.md), as of 2026-12-28.
Line numbers refer to the version in commit 2897196. trust.md has been partly rewritten since.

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

## Serverless version

Status: raised by the author on 2026-12-28. trust.md no longer has a trust server section, so this is treated as the base.
Where it conflicts with later sections, this one is the newer proposal.

### The user key

The author proposed this on 2026-12-28, replacing an earlier idea of computing the key from a phrase:

- The user key is random, and stored encrypted with a passphrase.
- Changing the passphrase re-encrypts the same key, so the user's identity stays the same.

The passphrase alone is useless without a locked copy of the key.
But changing it only protects copies that get replaced. An old copy still opens with the old passphrase, forever.
Anyone holding a copy can also test guesses offline, with no limit on attempts.

Decided by the author on 2026-12-28: no device has a privileged position.
That rules out keeping locked copies only on chosen "key holder" devices, so every device stores one.

The passphrase is then all that protects the user key on a stolen device:

- People may choose their own (decided 2026-12-28). Offer a generated one too: six random words from a 7,776-word list give about 77 bits.
- Stretch it with a slow function such as Argon2id.
- Say clearly that a weak one means a stolen device can become a stolen identity.

After a passphrase change, the new locked copy syncs to every device, signed by the user key and numbered so an old copy can't replace it.
If two devices change it at once, any fixed rule for picking one works, because both unlock the same key.

### Adding a device

1. The new device creates its own device key and shows the public half as a QR or short code.
2. Any existing device scans it, and the user enters the passphrase there.
3. That device signs a certificate: "this device key belongs to this user." It then forgets the unlocked key.
4. The new device stores the certificate, the user's public key and a locked copy of the user key.
5. It shows the certificate whenever it connects, and can now add other devices itself.

Certificates replace the versioned device list. Each stands alone, so adding two devices at once can't conflict.

The device key is never copied. Only the locked user key is, and it's the same on every device.

The new device must also check that it's joining the right user, or someone else on the network could adopt it.
Both screens can show a short code computed from both public keys, for the user to compare.

### Adding a device ahead of time with Nix

The same steps work without the new device being present:

1. Generate its device key, and store the private half with sops.
2. On any existing device, run a command that takes the public half and the passphrase, and prints a certificate.
3. Put the certificate and the user's public key in the Nix config. Both are public.

The locked user key should stay out of the Nix store, which every local user can read, and out of public repos.
The device can receive it from a peer on first sync, or through sops.

With sops, one shared secret works for every machine, and also serves as the offline backup if its age key is backed up elsewhere.
Treat that copy as a starting value only: a newer locked copy in the database wins, so a rebuild can't undo a passphrase change.
Git history keeps old versions, which still open with the age key plus the old passphrase.

With this, `trusted_public_keys` can become one user public key, so adding a device no longer means editing every machine.
Revocations are saved in the database and always beat a certificate in the config, so a rebuild can't bring back a removed device.

### Removing a device

Any remaining device, given the passphrase, signs a permanent revocation, which peers pass along and never delete.
A peer that hasn't heard about it will still accept the removed device.
Expiring certificates would limit that, but means renewing every device from time to time.

The lost device still has its locked copy, and changing the passphrase doesn't affect that copy.
The old passphrase must therefore stay secret even after it's changed.
If both the device and its passphrase are stolen, the user has to move to a new user key.

Any one surviving device, plus the passphrase, is enough to rebuild the set of devices.
An offline backup of the locked copy covers losing all of them, though it restores the identity and not the data.

### Sharing with another user

Both people exchange user public keys directly, for example by scanning each other's QR codes.
Member lists become signed "add" and "remove" records that sync between the space's members.
The space owner's **user key** signs them (trust.md, 2026-12-28), not a device key as later sections say.
A stolen device then can't add members without the passphrase, and revoking a device never casts doubt on past records.
Each record names the space's ID, the member's public user key, and whether they may read or write.
There needs to be a rule for an add and a remove made at the same time. Letting the remove win is safest.

### What a server still helps with

- **Being online:** two devices can only sync while both are on. An always-on machine fixes this, and is just another device with a certificate.
- **Being found:** LAN broadcast, listed addresses and Tailscale work today. Other networks need a lookup or relay service, which doesn't need to be trusted.

If the unlocked user key leaks, the identity is lost, and every contact has to verify a new key.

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

Requirement from the author (2026-12-28): users on different servers must be able to share.
The example is sharing todos with a brother who runs his own server.

I'd support that from the first trust server, but by having devices contact both servers, not by having servers trust each other:

1. You send your brother an invite containing your user key, your server's address and the space's ID.
2. He accepts, and his reply gives you his user key and his server's address. You verify each other's keys.
3. Your device adds his user key to the space's member list, which lives on your server because you own the space.
4. Your devices fetch his device list from his server. His devices fetch the member list from yours.

Each server answers requests signed by a user key it has been told about, even if that user has no account there.
Everything fetched is signed by a user, so neither server has to be trusted.

This avoids lines 46-50: servers trusting each other, sharing user directories and routing between servers.
The costs are:

- Your brother's devices depend on your server being up for updates to your space, unless they can reach your devices directly.
- Each server sees the other user's IP addresses and when they connect.
- Changing servers needs a signed "I've moved" record, or contacts lose track of you.

Servers could later forward messages for their users, which would hide IP addresses and need fewer connections.
That can be added without changing who trusts whom.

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

Space encryption can wait until a server stores blocks.
Until then, blocks only go to devices that are allowed to read them, so checking the member list before sending is enough.
Waiting also postpones locked space keys, replacing keys after a removal, and comparing encrypted contents.
The cost is a second block format change later.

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

Rewritten 2026-12-28 for the serverless version. User A owns space S and shares it with user B.

**Setup.** A's device creates S: a random space key, and an ID containing A's public user key, so anyone can tell who owns it.

**Sharing.**

1. A and B exchange public user keys in person, or compare a short code.
2. A enters their passphrase. A's user key signs a member record: space S, B's public user key, read and write, version 1.
3. The record syncs to A's other devices.

**Handing over the key.** When one of B's devices connects to one of A's:

1. Each proves it holds its device key, and shows its certificate.
2. A's device checks that B's user key signed the certificate, that it isn't revoked, and that a member record names B's user key.
3. A's device encrypts the space key to B's device, and sends it with the member records and S's blocks.
4. B's device checks that the member record is signed by the owner named in S's ID. B accepts the space.

B's device can then do the same for B's other devices, and for any other member's.

**Writing.** B's device encrypts a block with the space key and signs it with its device key. A receiver checks:

> block -> B's device key -> B's certificate -> B's user key -> member record -> A's user key -> S's ID

Certificates and member records travel with the blocks, so a receiver can check blocks from devices it has never met.

**Removing B.** A's user key signs a newer record removing B, and A's device creates a new space key for the remaining members.
Devices stop sending S to B and reject B's new blocks. B keeps whatever they already had.

Encrypting the space key to a device needs an encryption key pair (X25519) next to its Ed25519 signing pair.
The certificate must cover both public halves.
Before space encryption exists, the key steps drop out and the rest works unchanged.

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
- **Future timestamps** become an attack once other people can write. `Block.supersedes` picks the latest `modified_at`, so a member could date an edit far ahead and block later edits to it. Nodes need a limit on how far ahead they accept.
- **Local queries** need readable contents, because index functions take a `Block`. Once blocks are encrypted, a node has to keep both the signed encrypted form for forwarding and a readable form for apps.
- **Signed blocks** must be stored and forwarded exactly as received, or their signatures stop matching.

## Suggested order

1. Spaces and per-app access, set in config
2. Connection encryption
3. User keys, device certificates and revocations, without a server
4. Member records and signed blocks, shared directly between users
5. Finding and reaching devices on other networks
6. Space encryption, then optional servers that store and forward data

Spaces come first because they change the block format and database key.
That's much easier before the budgeting app holds real data.

## Open questions

1. Is the guarantee in the summary the one you want?
2. Do you need read-only members?
3. Is losing the data acceptable if you lose your secret, recovery code and all your devices?
4. How should nodes treat old-looking edits from a removed member? They could be genuine edits that arrived late, or backdated ones. I don't have a good answer yet.
