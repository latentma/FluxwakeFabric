# Security policy

## Intended environment

Run ClusterMemoryBus between Macs you control on a trusted, isolated network. TCP payloads, RDMA control records and benchmark data have **no built-in encryption or peer authentication**. A successful handshake checks protocol compatibility. Session IDs, epochs, exact lengths and result checks cannot establish peer identity.

- Use loopback for a first TCP test. For two Macs, bind to the intended interface and restrict inbound access to the expected peer. Avoid public listeners and port forwarding.
- Use synthetic, non-sensitive inputs. Direct memory registration exposes the application's selected local buffers to the controller. Keep each allocation alive and exclusively owned until all communications and GPU work using it have finished.
- Treat any optional JACCL adapter as executable native code. Build it from a reviewed revision and load only a file you control.
- On a failed transfer, discard partially written output and retire the session. Never recycle a page that may still be in use. See [buffer ownership](docs/architecture.md#buffer-ownership).

## Reporting a vulnerability

For possible memory corruption, unintended data disclosure, unsafe buffer reuse or another security concern, use **Security → Report a vulnerability** on the GitHub repository if available. GitHub explains [private vulnerability reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately).

If that option is unavailable, open a blank issue requesting a private contact. Include only the request for a channel. Keep the technical details, logs and reproducer private until you can share them securely.

In the private report, describe the affected revision, macOS and SDK versions, transport, impact and smallest synthetic reproducer. Replace any IP addresses, account names, local file paths, device identifiers and credentials. Coordinate disclosure with maintainers so a fix and guidance can be prepared.

## Maintenance scope

Reports against the current default branch are welcome. Include the affected commit even if you first saw the problem in an older build. There is no promised backport schedule or response deadline.
