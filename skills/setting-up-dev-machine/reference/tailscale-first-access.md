# Reach a new server over Tailscale

Use this before [bootstrapping the managed base](../SKILL.md) when the
server is reachable for SSH only through a tailnet. Use the provider
console, cloud-init, or an existing trusted SSH path for first access.
The machine that runs the bootstrap agent's SSH commands also needs
access to the tailnet.

## Prepare and enroll the server

Provision the target sudo user with an SSH public key and a running
OpenSSH server. Install Git and etckeeper first. If `/etc/.git` does
not exist, run `sudo etckeeper init` so the subsequent apt repository
and service changes can be recorded.

- **Provider console or existing SSH access.** Follow the Ubuntu
  installation instructions for the host's release. Run
  `sudo tailscale up` on the server and complete the sign-in at the
  URL it prints. Use `tailscale ip -4` to get the address if you
  need it before MagicDNS is available. [Tailscale Linux installation](https://tailscale.com/docs/install/linux)
- **Cloud-init.** Provision the user, SSH key, and etckeeper before
  installing Tailscale. Enroll with a short-lived, single-use auth
  key scoped to the server's intended tag. Supply the key through
  the provider's provisioning or secret mechanism and keep it out of
  Git. The vendor example's exit-node and Tailscale SSH options can
  be omitted for ordinary SSH. [Tailscale cloud-init guide](https://tailscale.com/docs/install/with-cloud-init)

## Verify SSH and record the installation

Check that tailnet policy permits TCP port 22 from your SSH client to
the server. From that client, open a fresh SSH session using the
server's MagicDNS name or Tailscale IP, and confirm that the target user
can run sudo. Keep the first-access path until the new one works.
OpenSSH uses the user's SSH key. If you enable Tailscale's own SSH
server, also configure its SSH access rules. [Tailscale SSH guide](https://tailscale.com/docs/features/tailscale-ssh)

After the base setup creates server-config, list `tailscale` in
`host/apt-packages.txt` even if it appears in the captured apt baseline.
List `openssh-server` there too if you added it. Record the apt source
and keyring as an idempotent `host/scripts.d/` script and commit the
installation method. Enroll a replacement host separately using its own
credentials.
