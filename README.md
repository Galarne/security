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
- reuses a post-quantum age key on the YubiKey, or creates one: touch required on every decryption, no PIN. If the YubiKey only holds an older non post-quantum key, a new one is offered as main key, the old one still decrypts (see [Main key and rotation](#main-key-and-rotation)).

Then open a new terminal.

### Usage

Each project has its own encrypted file, `./.env.secure` by default:

```sh
cd my-project
senv init      # encrypt ./.env into ./.env.secure (empty if ./.env is missing), then offer to wipe ./.env
senv load      # load the variables into the current shell
senv edit      # decrypt, open in vim, re-encrypt
```

| Command | Effect |
|---------|--------|
| `senv setup` | dependencies, installation, `~/.bashrc` / `~/.zshrc`, YubiKey key |
| `senv create-new-encryption-key [name]` | create a post-quantum age key on the YubiKey (touch, no PIN); it becomes the main key (`setup-key`: alias) |
| `senv remove-encryption-key` | list the YubiKey age keys (technology, creation date, last use on this machine, main key), offer to re-encrypt the known files still using the chosen one, then delete it (never the main key) |
| `senv register` | save the YubiKey identities (decryption) and the main key (encryption) |
| `senv init [.env] [output]` | encrypt a plaintext `.env` (default `./.env`) into `output` (default `<.env>.secure`, e.g. `.env.prod` -> `.env.prod.secure`); creates an empty encrypted file if the `.env` is missing |
| `senv decode [file] [output]` | decrypt into a plaintext `.env` (default: the name without `.secure`, e.g. `.env.prod.secure` -> `.env.prod`) |
| `senv load [file]` | decrypt and export the variables; offers to re-encrypt a file that does not use the main key |
| `senv unset [file]` | decrypt and remove those variables from the current shell |
| `senv edit [file]` | edit in vim, then re-encrypt (creates the file if missing) |
| `senv rotate [file]` | re-encrypt the file with the main key (any YubiKey key decrypts, PIN asked if needed; `rekey`: alias) |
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
| `SENV_DIR` | `~/.config/senv` | all keys for decryption (`identity.txt`), main key (`recipients.txt`, `main-identity.txt`), local usage history (`usage.txt`) |

### Main key and rotation

senv encrypts with a single **main key** (`recipients.txt`). The other "touch, no PIN" keys of the YubiKey are kept in `identity.txt` and still decrypt older files.

Keys created before age-plugin-yubikey 0.6 (`age1yubikey1...`) are not post-quantum ([age-encryption.org/pq-warning](https://age-encryption.org/pq-warning)); age warns about them. New keys are hybrid ML-KEM-768 + P-256 (`age1tagpq1...`, `--type tagpq`). Requires age 1.3+ and age-plugin-yubikey 0.6+.

```sh
senv create-new-encryption-key   # new post-quantum key, becomes the main key; old keys still decrypt
senv load                        # file not encrypted with the main key: message, then offers to re-encrypt it [Y/n]
senv rotate [file]               # or re-encrypt one file explicitly (default ./.env.secure)
```

- A file is first decrypted with the main key only; age-plugin-yubikey skips a non-matching key without asking for a touch. If it does not match, the other keys are tried (second touch) and a message is shown.
- `decode` and `unset` show the message; `edit` re-encrypts with the main key even without changes.
- The previous version of a re-encrypted file is kept in `<file>.bak`.
- Usage history: every successful decryption or encryption is recorded in `$SENV_DIR/usage.txt` (no secret): last use of each key, and last key seen for each file (absolute path).
- Decommissioning: `senv remove-encryption-key` lists the keys (post-quantum or not, creation date, last use on this machine, main key). For the chosen key, it lists the files of this machine still encrypted with it and offers to re-encrypt them, warns if some remain or if the key has never been used here (check your other machines), then deletes it with `ykman` (certificate, and the private key on firmware 5.7+) and runs `register`. Without `ykman`, it prints the commands to run. A deleted key can no longer decrypt anything: the history only knows the files used on this machine.
- The post-quantum part of a YubiKey hybrid key is stored sealed on the YubiKey; see the age-plugin-yubikey README for its local security trade-offs.

### Safeguards

- `init` reads the `.env` in memory and offers to wipe it (overwritten with zeros, then deleted). Otherwise, keep it out of git (`.gitignore`).
- `decode` and `unset` work in memory only: the plaintext is never written to disk, and its content is never evaluated as shell code.
- `edit` uses a temporary file (in `/dev/shm` on Linux), with no swap, viminfo, backup or undo, wiped on exit, even on Ctrl-C.
- `edit`, `load` (re-encryption) and `rotate` keep the previous version in `<file>.bak`.

## scw-env

Node module (18+, no dependencies) loaded with `node --import` that populates `process.env` from the Scaleway Secret Manager before the application starts. The server's `.env` only holds the Scaleway credentials.

```dockerfile
COPY scw-env.mjs /opt/scw-env.mjs
CMD ["node", "--import", "/opt/scw-env.mjs", "server.js"]
```

Naming rules, IAM, rotation and tests: see [scaleway/README.md](scaleway/README.md). Examples: [scaleway/examples/](scaleway/examples/).

## License

[MIT](LICENSE)
