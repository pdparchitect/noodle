#!/bin/zsh
[ -n "${ZSH_VERSION:-}" ] || exec zsh "$0" "$@"
# ROOK_DATA_CONTAINER selects development (the default) or production. To build a separate Debug
# instance, set ROOK_INSTANCE_BUNDLE_ID and optionally ROOK_INSTANCE_NAME.
exec zsh "${0:A:h:h:h:h}/scripts/build-incubator-app.sh" Rook "$@"
