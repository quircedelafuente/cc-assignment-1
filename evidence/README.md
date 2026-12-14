# Evidence

What was captured, and where each file is used in the main README.

| File | Part | Shows |
|:--|:--|:--|
| `a-local-run.txt` | A | GREETING override, the counter surviving `docker rm -f` on the named volume, uid 10001, and `PORT=9000` |
| `b1-sizes.txt` | B1 | `docker image ls` for the three builds and `docker history` of each |
| `b1-attribution.txt` | B1 | Where the ~11 MB between B and C goes, measured inside the images |
| `b1-first-multistage-attempt.txt` | B1 | My first multi-stage attempt, larger than B, and why |
| `b2-cache.txt` | B2 | Rebuild after a one-line change to `app.py`: only the last `COPY` reruns |
| `b3-cache.txt` | B3 | The same change against `Dockerfile.worse`: five steps rerun, including `pip install` |
| `c1-acr.txt` | C | `cc-demo:1.0` in Azure Container Registry, with the digest the push printed |
| `c2-aci.txt` | C | The container group `Running` with its public IP and user-assigned identity |
| `c3-request.txt` | C | `200` from all three endpoints over the public IP, the container logs, and the counter reset after a restart |
| `c4-secure-var.txt` | C | The secure variable reading `null` through the control plane |
| `c5-cleanup.txt` | C | The resource group deleted |

All terminal output is kept as text. No screenshots: the resource group was deleted as soon
as the evidence was captured.
