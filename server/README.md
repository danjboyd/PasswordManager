# Installing the server

Nothing is published yet, so build it first, on Debian 13:

    make -C server ARLEN=/path/to/Arlen
    make -C server page          # needs: rustup target add wasm32-unknown-unknown
    server/package/debian/build.sh

There are two ways to install it. Each takes under a minute, and neither touches the
other.

## On Debian 13

    sudo apt install ./vaultserver_*.deb
    sudo vaultserver setup

Setup asks which address people's devices will use, starts everything, checks that it works
and prints the first invitation. In Vault, choose "Use an invitation" and paste it.

Before a release, try the package on a clean machine with `server/package/machine-test.sh`.

It backs up every night to `/var/lib/vaultserver/backups`. Keep copies on another computer.

If the machine is lost, install the server on a new one, run `setup`, then `restore` with
a copy. The new machine can't know whom you disabled after that copy was made, so disable them
again. If it had its own certificate, the new one has another. Vault notices, and shows
**Compare…** on its Server page. Read people the end of a new invitation: it must match. To
spare them that, also keep a copy of `/etc/vaultserver/certificate.pem` and `key.pem`, and put
both back before `setup`. Guard that copy: whoever has the key can pose as your server.

| To | Run |
|---|---|
| Invite someone else | `sudo vaultserver invite NAME` |
| Look for faults | `sudo vaultserver doctor` |
| Put a backup back | `sudo vaultserver restore FILE` |
| Let the internet reach only the Send to computer page | `sudo vaultserver setup --address NAME --page-address OTHER-NAME` |
| See everything else | `vaultserver help` |

## In containers, on Ubuntu or anything else with Docker

Take the folder `server/package/container` and the package there, and make the image:

    container/build.sh vaultserver_*.deb

Then, in that folder, with the address people's devices will use:

    echo VAULT_ADDRESS=192.168.1.5 >.env && docker compose up -d --wait
    docker compose exec server vaultserver invite

`compose.yaml` says what else `.env` can hold. The commands above are the same, after
`docker compose exec server`. Copy the backups out with
`docker compose cp server:/var/lib/vaultserver/backups .`

`docker compose down` keeps what people stored. `docker compose down -v` deletes it all.

## Settings

Settings such as another database are in `/etc/vaultserver/environment`.

**Don't keep real passwords here yet.** Nobody outside the project has reviewed it.
