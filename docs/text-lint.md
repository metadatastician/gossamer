# Desktop text lint

The Linux desktop package includes a text checker that works with any editor or shell producing UTF-8 text. Copy text from an application and launch **Gossamer Text Lint** from the desktop application menu. In a Gossamer GTK frame, **Locks → Lint clipboard** or **Ctrl+Alt+K** opens the same findings window. To invoke it while another app has focus, bind `gossamer lint --clipboard --window` in your desktop's keyboard settings. Checks run on demand and leave the source and clipboard intact.

## Files, streams and selections

```sh
gossamer lint draft.txt
printf 'This this repeats.\n' | gossamer lint
gossamer lint --clipboard
gossamer lint --selection --window
```

Use `--selection` with desktops that expose a primary selection. Files and standard input work without a graphical display. Each provider receives the same UTF-8 bytes, including trailing newlines. The command exits with 0 for clean text, 1 for findings and 2 for a provider or input error.

## Vale

Install the Vale CLI on your PATH. The packaged Vale provider checks repeated words with its built-in rule. For different checks, put a Vale configuration in `$XDG_CONFIG_HOME/gossamer/vale.ini` (default `~/.config/gossamer/vale.ini`) or set `VALE_CONFIG_PATH`. Add your Vale style packages there and enable them for `*.txt`. All input is checked as plain text. [Vale configuration and CLI](https://docs.vale.sh/topics/cli)

## Add a provider

Place an executable you trust in `$XDG_CONFIG_HOME/gossamer/lint.d/`. Its filename is its provider name. For example, this script reports lines containing a draft marker:

```sh
#!/bin/sh
awk '/DRAFTWORD/ { printf "%d:%d: Unresolved DRAFTWORD\n", NR, index($0, "DRAFTWORD"); found=1 }
     END { exit found ? 1 : 0 }'
```

Make the file executable. On the next run Gossamer invokes each installed provider by filename, in sorted order, with the text on standard input and no arguments. Write diagnostics to standard output, errors to standard error, and use the exit codes above. The report identifies each provider. `--provider NAME` runs only the named provider. A user-installed provider named `vale` replaces the packaged adapter. Compresence can use this same interface when its CLI is available.
