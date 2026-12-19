# Server listing format

Back to the [user guide](user-guide.md).

A listing is a small JSON file that names a set of servers. The launcher's Directory view fetches a listing you add by URL, shows its servers with live status, and adds the ones you pick as normal profiles. The launcher ships with no listing; anyone can host their own.

## Example

```json
{
  "name": "Example Servers",
  "servers": [
    {
      "name": "Example Server",
      "hostname": "game.example.com",
      "versionURL": "https://game.example.com/version",
      "assetURL": "https://assets.example.com/"
    }
  ]
}
```

## Fields

- Top level: `name` (the listing's display name) and `servers` (an array, possibly empty).
- Each server: `name` (display name and the default profile name), `hostname`, `versionURL`, `assetURL`. The last three are exactly the three values of the game's `cake.cfg`.
- Unknown fields are ignored, so the format can grow.

## Limits

A listing that breaks any of these is refused as a whole, with a message naming the entry number (never a value):

- At most 64 KB.
- At most 100 servers.
- Names at most 100 characters; bidirectional and control characters are stripped from names.
- Every field is a non-empty single-line string; each value at most 2048 characters.

## Hosting

- Serve it as a static file over https (plain http works only for localhost). The response must be HTTP 200 directly: redirects are refused.
- The launcher sends nothing about the user's profiles when it fetches a listing.
- Opening a listing probes every server in it once with a read-only GET, so the listing's operator and each listed host can see the request.
- The status check makes a TCP connection to each listed `hostname` on the game port, including private and LAN addresses. Version and asset probes are https only (plain http only for localhost). This is accepted and covered by the trust warning below.
- A listing can point the game at any server. Only add listings you trust. Adding a server always shows a preview first, and nothing connects until you press Play.
