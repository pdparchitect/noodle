# Changelog

Noodle Push deploys from `main` whenever `Push/` changes; this file records what each version does.

## [Unreleased]

### Added

- A Hub can alert a phone that granted it alerts when something waits there. The alert says only "Something new from your bots"; what it is about is encrypted for the phone. Alerts have limits of their own: at most 30 an hour from one Hub to one phone.
- A phone that leaves a Hub can end what it granted it, calls and widgets included, without waiting for the grant to expire, and lift that when it joins again.
- Paired devices can look up a Hub’s encrypted address for ten minutes after each update. Address lookups have separate limits from calls and widgets.

- Signed widget grants let a Hub ask WidgetKit to refresh. Apple receives only a notice that content changed.

- Noodle Push, the service that rings an iPhone for a bot's call when Noodle Mobile is closed or away from its Hub. The phone registers its VoIP token and gets it back sealed; a Hub the phone granted calls rings it through Apple's VoIP push. Push keeps no database.

### Changed

- Noodle's source is now under the Functional Source License instead of Apache 2.0: free to use, read and change for anything except a competing product, and each version becomes Apache 2.0 two years after its release. Earlier versions stay under Apache 2.0.
