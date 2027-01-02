I want to make it so that I can declare a daemon configuration for beelding in a good way.
I think what I need to do is:

- Take `UserEncrypted` out of `TrustStore`, and make it accept a `*const User`.
