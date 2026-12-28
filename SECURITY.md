# Security

If you find a security problem in Dimensions, please report it privately and not in a public issue: on this repository, choose
[**Security → Report a vulnerability**](https://github.com/pneumothorax6125/Dimensions/security/advisories/new).

Dimensions is a fork of [SimplMaker](https://github.com/atlemo/SimplMaker). If the problem is in SimplMaker too, please also report it
there, the way its own security page says. Please don't send it problems that only Dimensions has.

Dimensions is a desktop app that works offline. The places where it talks to the network are an optional local server for AI assistants
(off by default, bound to this Mac, protected by a secret token) and an optional link to your own 3D printer on the home network. A
build that is given an update feed or a statistics account of its own also checks for updates (Sparkle, over HTTPS, with signed
archives) or sends anonymous usage statistics; a build you make yourself does neither. Reports about any of them are welcome, as are
reports about files that crash or hang the app when opened.

There are no releases yet, so fixes go into the `main` branch.
