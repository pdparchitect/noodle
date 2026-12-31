// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#if !os(Windows)
extension ShellCompletion {
    /// Only a fixed executable name is inserted in these scripts. The shell owns filename
    /// completion and word quoting. Never evaluate a command line or the server's answer.
    public func script(for shell: String) -> String? {
        switch shell {
        case "bash":
            return #"""
            _\#(program)() {
                local kind word quoted current=${COMP_WORDS[COMP_CWORD]}
                COMPREPLY=()
                while IFS= read -r word; do
                    case "$current" in
                        \"*) quoted=${word//\\/\\\\}
                             quoted=${quoted//\"/\\\"}
                             quoted=${quoted//\$/\\\$}
                             quoted=${quoted//\`/\\\`} ;;
                        \'*) quoted=${word//\'/\'\\\'\'} ;;
                        *) printf -v quoted '%q' "$word" ;;
                    esac
                    COMPREPLY+=("$quoted")
                done < <(command \#(program) __complete bash "$((COMP_CWORD - 1))" "${COMP_WORDS[@]:1}" 2>/dev/null | {
                    IFS= read -r kind || exit 0
                    case $kind in
                        files|folders)
                            local action=file
                            [[ $kind == folders ]] && action=directory
                            while IFS= read -r word; do
                                [[ -d $word ]] && word+=/
                                printf '%s\n' "$word"
                            done < <(compgen -A "$action" -- "$current") ;;
                        words) cat ;;
                    esac
                })
                if [[ ${#COMPREPLY[@]} == 1 && ${COMPREPLY[0]} == */ ]]; then
                    compopt -o nospace 2>/dev/null || :
                fi
            }
            complete -F _\#(program) \#(program)
            """#
        case "zsh":
            return #"""
            #compdef \#(program)
            _\#(program)() {
                local -a reply
                local -a args=("${(@Q)words[2,-1]}")
                args[CURRENT-1]=${PREFIX-$args[CURRENT-1]}
                reply=("${(@f)$(command \#(program) __complete zsh "$((CURRENT - 2))" "${args[@]}" 2>/dev/null)}")
                case $reply[1] in
                    files) _files ;;
                    folders) _files -/ ;;
                    words) (( ${#reply} > 1 )) && compadd -- "${reply[@]:1}" ;;
                esac
            }
            if [[ $funcstack[1] == _\#(program) ]]; then
                _\#(program) "$@"
            else
                compdef _\#(program) \#(program)
            fi
            """#
        case "fish":
            return #"""
            function __\#(program)_complete
                set -l before (commandline -opc)
                set -l words (commandline -op)
                set -l reply (command \#(program) __complete fish (math (count $before) - 1) $words[2..] 2>/dev/null)
                switch "$reply[1]"
                    case files
                        __fish_complete_path
                    case folders
                        __fish_complete_directories
                    case words
                        printf '%s\n' $reply[2..]
                end
            end
            complete -c \#(program) -f -a '(__\#(program)_complete)'
            """#
        default: return nil
        }
    }
}
#endif
