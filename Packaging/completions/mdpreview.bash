# bash completion for mdpreview: its options, then file names, Markdown files (and folders) first; other files are
# offered when no Markdown file or folder matches. Installed by the Homebrew formula into etc/bash_completion.d, which
# bash-completion loads; or source this file from ~/.bash_profile. Written for macOS's bash 3.2 too: no compopt, no
# associative arrays, no mapfile, and no reliance on extglob.

# shellcheck disable=SC2207 # compgen's words have no spaces, and mapfile is not in bash 3.2
_mdpreview() {
  local cur prev word i colours="auto always never" IFS=$' \t\n'
  cur=${COMP_WORDS[COMP_CWORD]}
  prev=""
  if (( COMP_CWORD > 0 )); then prev=${COMP_WORDS[COMP_CWORD - 1]}; fi
  COMPREPLY=()

  # After --, every word is a file name.
  local options_ended=0
  for (( i = 1; i < COMP_CWORD; i++ )); do
    [[ ${COMP_WORDS[i]} == -- ]] && options_ended=1
  done

  if (( ! options_ended )); then
    # --color=al: bash 4 and later split the words at the = (it is in COMP_WORDBREAKS), so the word is "al" after
    # "--color" and "=", or "=" itself straight after the =; bash 3.2 keeps --color=al as one word. Either way readline
    # replaces only the text after the =, so the reply is the bare choice, unless = has been taken out of
    # COMP_WORDBREAKS, when readline replaces the whole word and the reply keeps its option.
    if [[ $cur == = ]] && [[ $prev == --color || $prev == --colour ]]; then
      COMPREPLY=($(compgen -W "$colours"))
      return 0
    fi
    if [[ $prev == = ]] && (( COMP_CWORD > 1 )); then
      word=${COMP_WORDS[COMP_CWORD - 2]}
      case $word in
        --color | --colour) COMPREPLY=($(compgen -W "$colours" -- "$cur")); return 0 ;;
        --width) return 0 ;;
      esac
    fi
    case $cur in
      --color=* | --colour=*)
        local prefix="${cur%%=*}="
        [[ $COMP_WORDBREAKS == *=* ]] && prefix=""
        COMPREPLY=($(compgen -P "$prefix" -W "$colours" -- "${cur#*=}"))
        return 0 ;;
      --width=*) return 0 ;;
    esac
    # --width takes a number, which there is no list of.
    [[ $prev == --width ]] && return 0
    if [[ $cur == -* ]]; then
      local listed="--color=auto --color=always --color=never --width --help -h --version -"
      [[ $cur == --colou* ]] && listed="--colour=auto --colour=always --colour=never"
      COMPREPLY=($(compgen -W "$listed" -- "$cur"))
      return 0
    fi
  fi

  local file markdown=() everything=()
  IFS=$'\n'
  for file in $(compgen -f -- "$cur"); do
    everything[${#everything[@]}]=$file
    if [[ -d $file ]]; then
      markdown[${#markdown[@]}]=$file
    else
      case $file in
        *.md | *.markdown | *.mdown | *.mkd | *.mkdn | *.mdwn) markdown[${#markdown[@]}]=$file ;;
      esac
    fi
  done
  if (( ${#markdown[@]} > 0 )); then
    COMPREPLY=("${markdown[@]}")
  else
    COMPREPLY=("${everything[@]}")
  fi
  return 0
}

complete -o filenames -F _mdpreview mdpreview
