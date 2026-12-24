# Installing the server

For Debian 13. The package isn't published yet, so build it first:

    make -C server ARLEN=/path/to/Arlen
    server/package/debian/build.sh

On the server:

    sudo apt install ./vaultserver_*.deb
    sudo vaultserver setup

Setup asks which address people's devices will use, starts everything, checks that it works
and prints the first invitation. In Vault, choose "Use an invitation" and paste it.

It backs up every night to `/var/lib/vaultserver/backups`. Keep copies on another computer.

| To | Run |
|---|---|
| Invite someone else | `sudo vaultserver invite NAME` |
| Look for faults | `sudo vaultserver doctor` |
| Put a backup back | `sudo vaultserver restore FILE` |
| Let the internet reach only the Send to computer page | `sudo vaultserver setup --address NAME --page-address OTHER-NAME` |
| See everything else | `vaultserver help` |

Settings such as another database are in `/etc/vaultserver/environment`.

**Don't keep real passwords here yet.** Nobody outside the project has reviewed it.
