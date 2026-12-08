# fish completion for mdpreview: its options, then file names with Markdown files first, then folders, then every other
# file. Installed by the Homebrew formula into share/fish/vendor_completions.d. Written for fish's complete builtin,
# complete(1).

# File names come only from the list below, which __fish_complete_suffix orders Markdown first; -k keeps that order.
complete -c mdpreview -f -k -a '(__fish_complete_suffix .md .markdown .mdown .mkd .mkdn .mdwn)'

# - reads the document from standard input; offered once the word starts with -, beside the options.
complete -c mdpreview -n 'string match -q -- "-*" (commandline -ct)' -a - -d 'Read the document from standard input'
complete -c mdpreview -s h -l help -d 'Show help and exit'
complete -c mdpreview -l version -d 'Show the version and exit'
# No -r: the choice must be joined with =, as in --color=auto (mdpreview refuses --color auto).
complete -c mdpreview -l color -f -a 'auto always never' -d 'When to use colour'
complete -c mdpreview -l colour -f -a 'auto always never' -d 'When to use colour'
complete -c mdpreview -l width -x -d 'Wrap text to at most this many columns'
