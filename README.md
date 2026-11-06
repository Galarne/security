# Security

Two independent tools to get secrets out of plaintext `.env` files.

| Tool | For | Where the secrets live |
|------|-----|------------------------|
| [`senv`](senv/senv.sh) | the development workstation | an age-encrypted `.env`, decryptable only with a YubiKey |
| [`scw-env`](scaleway/README.md) | Node applications in production | the Scaleway Secret Manager |

## senv

Shell function (bash 3.2+ and zsh: Linux, macOS, Git Bash / MSYS2, WSL) that encrypts a project's `.env` with [age](https://github.com/FiloSottile/age) and [age-plugin-yubikey](https://github.com/str4d/age-plugin-yubikey). The private key stays in the YubiKey: every decryption requires touching it. Commands and file names autocomplete in bash and zsh.

### Installation

```sh
git clone <repo> && cd <repo>
bash senv/senv.sh setup
```

`setup`:

- checks the dependencies (`age`, `age-plugin-yubikey`, `vim`) and offers to install the missing ones (`brew` on macOS, `winget` on Windows, `apt-get` / `dnf` / `pacman` / `zypper` on Linux);
- installs `senv.sh` in `~/.config/senv/` (a symlink that follows `git pull`; a copy on Windows, so rerun `setup` after pulling);
- sources it from `~/.bashrc` (and `~/.bash_profile` for login shells) and from `~/.zshrc` when zsh is used;
- reuses an age key on the YubiKey, or creates one: touch required on every decryption, no PIN.

Then open a new terminal.

### Usage

Each project has its own encrypted file, `./.env.secure` by default:

```sh
cd my-project
senv init      # encrypt ./.env into ./.env.secure, then offer to wipe ./.env
senv decode    # load the variables into the current shell
senv edit      # decrypt, open in vim, re-encrypt
```

| Command | Effect |
|---------|--------|
| `senv setup` | dependencies, installation, `~/.bashrc` / `~/.zshrc`, YubiKey key |
| `senv setup-key [name]` | create an age key on the YubiKey (touch, no PIN), then `register` |
| `senv register` | save the YubiKey identity and the age recipient |
| `senv init [.env] [output]` | encrypt a plaintext `.env` (default `./.env`) into `output` (default `.env.secure` next to the `.env`) |
| `senv decode [file]` | decrypt and export the variables into the current shell |
| `senv unset [file]` | decrypt and remove those variables from the current shell |
| `senv edit [file]` | edit in vim, then re-encrypt (creates the file if missing) |
| `senv rekey [file]` | re-encrypt for the current key (migration from an older key, PIN asked if needed) |
| `senv version` | print the version |
| `senv help` | help |

`[file]` defaults to `./.env.secure`.

### File format

The same syntax as a regular `.env`. Only blank lines, comments and `NAME=value` lines are allowed, with an optional `export ` prefix. Any other line is rejected by `init`, `decode` and `edit`.

Values are taken literally, never interpreted by the shell: no globbing, no word splitting, no `$VAR` expansion, no `$(...)` execution.

```sh
# comment
URL=https://example.com/api   # trailing comment, removed
export TOKEN=[Sentry Auth Token]   # spaces and brackets kept: "[Sentry Auth Token]"
QUOTED="a # b"                # quoted: kept as is, "a # b"
LITERAL='$HOME'               # "$HOME", not expanded
```

Escaped quotes (`\"`) inside a quoted value are not supported.

| Variable | Default | Purpose |
|----------|---------|---------|
| `SENV_DIR` | `~/.config/senv` | identity (`identity.txt`) and recipient (`recipients.txt`) |

### Safeguards

- `init` reads the `.env` in memory and offers to wipe it (overwritten with zeros, then deleted). Otherwise, keep it out of git (`.gitignore`).
- `decode` and `unset` work in memory only: the plaintext is never written to disk, and its content is never evaluated as shell code.
- `edit` uses a temporary file (in `/dev/shm` on Linux), with no swap, viminfo, backup or undo, wiped on exit, even on Ctrl-C.
- `edit` and `rekey` keep the previous version in `<file>.bak`.

## scw-env

Node module (18+, no dependencies) loaded with `node --import` that populates `process.env` from the Scaleway Secret Manager before the application starts. The server's `.env` only holds the Scaleway credentials.

```dockerfile
COPY scw-env.mjs /opt/scw-env.mjs
CMD ["node", "--import", "/opt/scw-env.mjs", "server.js"]
```

Naming rules, IAM, rotation and tests: see [scaleway/README.md](scaleway/README.md). Examples: [scaleway/examples/](scaleway/examples/).

## License

[MIT](LICENSE)
