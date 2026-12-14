# Assignment 1 — Containerise and deploy

**Name:** Quirce de la Fuente
**Campus:** Segovia

## What this is

A small Flask API (`app.py`, unchanged apart from one comment line edited for B2) that
returns a greeting, a counter persisted to disk and a health check. I packaged it as a
multi-stage image on a pinned slim base that runs as an unprivileged user, takes all of
its configuration from environment variables and keeps its counter on a named volume,
then pushed it to Azure Container Registry and ran it on Azure Container Instances.

All builds were done on an arm64 Linux machine (Docker 29.1, BuildKit). Sizes in Part B
are therefore arm64 sizes; the image deployed to ACI was built with
`--platform linux/amd64`, because ACI only runs amd64.

## Build and run it locally

```bash
git clone https://github.com/quircedelafuente/cc-assignment-1.git cc-assignment-1 && cd cc-assignment-1
docker build -t cc-demo:1.0 .
docker volume create cc-demo-data
docker run -d --name cc-demo -p 8080:8000 -v cc-demo-data:/data \
  -e GREETING="Hola desde Segovia" cc-demo:1.0
until curl -sf localhost:8080/healthz >/dev/null; do sleep 0.5; done   # wait for Flask to start
curl localhost:8080/ && curl localhost:8080/count && curl localhost:8080/healthz
```

Expected output:

```
{"greeting":"Hola desde Segovia","hostname":"bb8af542e1fc"}
{"count":1,"stored_in":"/data/counter.json"}
{"status":"ok"}
```

Show the counter surviving a container restart (the container is removed, not just
stopped, and a new one is started on the same volume):

```bash
curl localhost:8080/count            # {"count":2,...}
docker rm -f cc-demo
docker run -d --name cc-demo -p 8080:8000 -v cc-demo-data:/data cc-demo:1.0
until curl -sf localhost:8080/healthz >/dev/null; do sleep 0.5; done
curl localhost:8080/count            # {"count":3,...}  - the volume kept the state
docker exec cc-demo id               # uid=10001(app) gid=10001(app)
```

The published port is chosen at `docker run` time (`-p <host>:8000`); the listening port
inside the container can also be moved with `-e PORT=9000 -p 9000:9000`. The full run,
including the GREETING override, the non-root uid and the volume test, is in
`evidence/a-local-run.txt`.

### Why the Dockerfile looks the way it does

- **Two stages.** The `build` stage creates a virtual environment in `/opt/venv` and
  installs `requirements.txt` into it. Only `/opt/venv` is copied into the `runtime`
  stage, so pip's download cache, the bytecode pip writes for itself while it runs and
  the requirements file never reach the final image.
- **`venv --without-pip`.** My first multi-stage attempt created the venv the default
  way, which puts a private copy of pip inside it. That copy travelled to the runtime
  stage, and the "optimised" image came out about 2 MB *larger* than the single-stage
  slim build (`evidence/b1-first-multistage-attempt.txt`: a 19.3 MB venv layer against a
  16.9 MB `pip install` layer). Installing into the venv from the outside with
  `pip --python /opt/venv/bin/python` leaves a venv that contains Flask and its
  dependencies and nothing else (5.89 MB).
- **Pinned base.** `python:3.12.12-slim-bookworm` in both stages, never `latest`.
- **User before directory.** The `app` user (uid 10001) is created first, then `/data`
  is created and `chown`ed to it, and only then is `VOLUME /data` declared. A new named
  volume is initialised from the image's mount point, including its ownership, so the
  process can write the counter. Doing it the other way round leaves a root-owned volume
  that the app cannot write to.
- **Instruction order.** Things that change least come first: base, user, dependencies,
  and `app.py` last. That is what makes B2 below cheap.
- **Configuration.** `GREETING`, `DATA_DIR` and `PORT` have defaults set with `ENV` and
  are all overridable with `-e`; nothing is hardcoded in the image that cannot be changed
  at run time.

## Configuration

| Variable | Default | What it does |
|:--|:--|:--|
| `GREETING` | `Hello from the container` | Text returned by `GET /`; proves configuration comes from outside the image |
| `DATA_DIR` | `/data` | Directory holding `counter.json`; the named volume is mounted here |
| `PORT` | `8000` | Port Flask listens on inside the container |

## Part B — layers and cache

### B1 — image size

Sizes are the sum of each image's layers from `docker history` (uncompressed). Docker 29
with the containerd image store shows a larger `DISK USAGE` column in `docker image ls`
(1.49 GB / 234 MB / 219 MB) because it also counts the compressed blobs it keeps; the
layer sums are what the question is about, and both orderings agree. The `CONTENT SIZE`
column (377 MB / 50.9 MB / 46.7 MB), which is also what `docker image inspect --format
'{{.Size}}'` returns here, is the compressed size a registry would store and a pull would
download: in those terms A → B saves about 326 MB and B → C about 4.2 MB, the same
conclusion.

| Build | Base | Stages | Size |
|:--|:--|--:|--:|
| A — single-stage, full base | `python:3.12.12-bookworm` | 1 | ≈ 1,111 MB |
| B — single-stage, slim base | `python:3.12.12-slim-bookworm` | 1 | ≈ 184 MB |
| C — my `Dockerfile` | `python:3.12.12-slim-bookworm` | 2 | ≈ 173 MB |

| Step | Saves | What left the image |
|:--|--:|:--|
| A → B | ≈ 927 MB | The build toolchain baked into the full base: compilers and `-dev` headers (592 MB layer), version-control and network tools (200 MB + 52 MB layers), and a fuller Debian root filesystem and Python install |
| B → C | ≈ 11 MB | What running pip leaves behind: pip's own bytecode (4.5 MB), standard-library bytecode compiled during the install (4.3 MB) and pip's HTTP cache (1.4 MB), measured in [`evidence/b1-attribution.txt`](evidence/b1-attribution.txt) |

Evidence (`evidence/b1-sizes.txt`, abridged to the layers that differ):

```
=== A (python:3.12.12-bookworm) ===
16.9MB   RUN pip install -r requirements.txt
74.2MB   RUN ... wget -O python.tar.xz ...           (CPython build)
20.2MB   RUN ... apt-get install ...                  (Python runtime libs)
592MB    RUN ... apt-get install ... gcc, make, lib*-dev ...   (buildpack-deps)
200MB    RUN ... apt-get install ... git, openssh, procps ...  (buildpack-deps:scm)
52.3MB   RUN ... apt-get install ... curl, wget, gnupg ...     (buildpack-deps:curl)
155MB    # debian.sh --arch 'arm64' out/ 'bookworm'

=== B (python:3.12.12-slim-bookworm) ===
16.9MB   RUN pip install -r requirements.txt
48.3MB   RUN ... savedAptMark ...                     (CPython build, cleaned)
10.4MB   RUN ... apt-get install ...                  (Python runtime libs)
108MB    # debian.sh --arch 'arm64' out/ 'bookworm'

=== C (my Dockerfile, runtime stage) ===
5.89MB   COPY /opt/venv /opt/venv
45.1kB   RUN groupadd ... useradd ... chown app:app /data
48.3MB / 10.4MB / 108MB  (same slim base layers as B)
```

**Attribution.** The two savings are not remotely the same size. A → B removes about
927 MB, roughly 83 % of image A, and almost all of it is in the base image's own layers:
the single biggest one (592 MB) is the `buildpack-deps` layer with `gcc`, `make` and
dozens of `lib*-dev` header packages, and two more (200 MB and 52 MB) add `git`, `ssh`,
`curl` and `wget`. Those exist so that `pip install` can compile packages from source.
This application never needs them: every one of its seven dependencies ships as a
pre-built wheel for linux/arm64, so the `pip install` layer is 16.9 MB on both bases. The
full base was paying for a compiler that never ran.

B → C removes about 11 MB, a 6 % trim, and it is not where I expected it to be. The
dependencies themselves are the same in B and C (≈ 5.7 MB including their bytecode).
What disappears is the residue of *running* pip inside the final image: when pip
executes it compiles its own modules to `.pyc` (4.5 MB in B's layer), it imports parts
of the standard library and writes their bytecode too (4.3 MB), and it keeps a download
cache in `/root/.cache/pip` (1.4 MB). In C all of that happens in the build stage and is
thrown away. pip itself is still in C, because it is part of the slim base image; a
multi-stage build cannot remove what the base ships, only what your own build adds.

So the base image did almost all of the work. Choosing slim over full was worth ~84×
more than adding a second stage.

**Generalising.** The B → C saving becomes very large when the *build* needs a heavy
toolchain that the *run* does not. Two examples:

- A Python service that depends on packages without a wheel for the target platform —
  for example `psycopg2` (not `-binary`) or a package with a C extension on an unusual
  architecture. On the slim base the single-stage build must `apt-get install
  build-essential libpq-dev` (a few hundred MB) and those packages stay in the image even
  if you try to remove them later, because the removal is a new layer on top of the one
  that added them. A multi-stage build compiles in the first stage and copies only the
  resulting site-packages and the small runtime library (`libpq5`).
- A compiled language. A Go service built on `golang:1.x` (~800 MB) can ship as a single
  static binary on `scratch` or `distroless` (~10–20 MB), because nothing but the binary
  is needed at run time. The same goes for a frontend whose `node_modules` and bundler
  are only needed to produce a folder of static files.

What makes the difference is the ratio between "what you need to build it" and "what
you need to run it". For this application that ratio is close to 1, so the second stage
has little to remove.

### B2 — changing one line of source

I changed one comment line at the top of `app.py` (an em dash replaced by a hyphen; the
diff is at the top of `evidence/b2-cache.txt`) and rebuilt with the real `Dockerfile`:

```
#7  [build 1/4] FROM python:3.12.12-slim-bookworm@sha256:593bd06e...   DONE
#10 [build 2/4] RUN python -m venv --without-pip /opt/venv            CACHED
#11 [build 3/4] COPY requirements.txt .                               CACHED
#9  [build 4/4] RUN pip --python /opt/venv/bin/python install ...     CACHED
#8  [runtime 2/5] RUN groupadd ... useradd ... chown app:app /data    CACHED
#12 [runtime 3/5] COPY --from=build /opt/venv /opt/venv               CACHED
#13 [runtime 4/5] WORKDIR /app                                        CACHED
#14 [runtime 5/5] COPY --chown=app:app app.py .                       DONE 0.0s
```

Every layer except the last came from cache. BuildKit decides whether a `COPY` can be
reused by checksumming the files it copies, and a `RUN` by its command plus the layer
underneath it. The only instruction whose input changed is `COPY app.py`, and it is the
last instruction in the Dockerfile, so nothing sits above it to be invalidated. The
`build` stage only ever sees `requirements.txt`, which did not change, so the
dependency install and the venv copy are reused as they are.

### B3 — making the cache worse

`Dockerfile.worse` is my Dockerfile with one structural change: the build stage copies the source
together with the requirements, *before* installing the dependencies:

```dockerfile
RUN python -m venv --without-pip /opt/venv
COPY requirements.txt app.py ./          # was: COPY requirements.txt .
RUN pip --python /opt/venv/bin/python install -r requirements.txt
...
COPY --from=build --chown=app:app /app.py .
```

I built it once to warm the cache, then made the same kind of one-line comment edit and
built again (`evidence/b3-cache.txt`):

```
#6  [build 2/4] RUN python -m venv --without-pip /opt/venv            CACHED
#7  [build 3/4] COPY requirements.txt app.py ./                       DONE 0.1s
#8  [build 4/4] RUN pip --python /opt/venv/bin/python install ...     DONE 3.3s
#9  [runtime 2/5] RUN groupadd ...                                    CACHED
#10 [runtime 3/5] COPY --from=build /opt/venv /opt/venv               DONE 0.1s
#11 [runtime 4/5] WORKDIR /app                                        DONE 0.1s
#12 [runtime 5/5] COPY --from=build --chown=app:app /app.py .         DONE 0.1s
```

Side by side with B2: one rebuilt step there, five here. Because `app.py` is now part of
the `COPY` that precedes `pip install`, editing it changes that layer's checksum, which
invalidates the install and every layer after it in the stage. The venv copy in the
runtime stage is rebuilt as well, because the venv it copies is a new layer (the fresh
install wrote new bytecode files), and `WORKDIR` and the final `COPY` follow it. With one
small dependency the reinstall costs 3.3 seconds; with a real dependency list it would be
minutes, on every edit.

**The rule I broke:** order instructions from least to most frequently changing, and copy
only the files a step needs right before that step — dependencies before source.

## Part C — Azure

Deployed on 14 December 2026 to my Azure for Students subscription, in `swedencentral`
(the subscription's policy allows only `germanywestcentral`, `switzerlandnorth`,
`swedencentral`, `belgiumcentral` and `italynorth`). The resource group was deleted once
the evidence below was captured.

### Build for the right architecture

My machine is ARM64 and ACI runs `linux/amd64`, so the image pushed to Azure was built for
that platform. It is the same Dockerfile; only the target changes:

```bash
docker buildx build --platform linux/amd64 -t cc-demo:1.0-amd64 --load .
```

### The `az` commands

```bash
export RG=rg-cc-a1-quirce
export REGION=swedencentral
export ACR=crcca1quirce$RANDOM            # was crcca1quirce4654

# Check which regions the subscription permits before choosing one
az policy assignment list --disable-scope-strict-match \
  --query "[].{policy:displayName, regions:parameters.listOfAllowedLocations.value}" -o json

az group create -n $RG -l $REGION
az acr create -g $RG -n $ACR -l $REGION --sku Basic

# Push: a short-lived token from my own az login, never written to the repository
az acr login -n $ACR
docker tag cc-demo:1.0-amd64 $ACR.azurecr.io/cc-demo:1.0
docker push $ACR.azurecr.io/cc-demo:1.0
az acr repository show-tags -n $ACR --repository cc-demo -o table

# Pull: a user-assigned managed identity with AcrPull on this registry only
az identity create -g $RG -n id-cc-a1 -l $REGION
ID_ID=$(az identity show -g $RG -n id-cc-a1 --query id -o tsv)
PRINCIPAL=$(az identity show -g $RG -n id-cc-a1 --query principalId -o tsv)
az role assignment create \
  --assignee-object-id $PRINCIPAL --assignee-principal-type ServicePrincipal \
  --role AcrPull --scope $(az acr show -n $ACR --query id -o tsv)

az container create -g $RG -n aci-cc-a1 -l $REGION \
  --image $ACR.azurecr.io/cc-demo:1.0 --os-type Linux \
  --cpu 1 --memory 1 --ports 8000 --ip-address Public \
  --restart-policy OnFailure \
  --acr-identity $ID_ID --assign-identity $ID_ID \
  --environment-variables PORT=8000 \
  --secure-environment-variables GREETING="Hello from ACI, configured by a secure variable"

IP=$(az container show -g $RG -n aci-cc-a1 --query ipAddress.ip -o tsv)
curl -i http://$IP:8000/
curl -i http://$IP:8000/count
curl -i http://$IP:8000/healthz
az container logs -g $RG -n aci-cc-a1

# The secure variable through the control plane
az container show -g $RG -n aci-cc-a1 --query "containers[0].environmentVariables" -o json

# Clean up
az group delete -n $RG --yes --no-wait
```

### What the evidence shows

| File | Shows |
|:--|:--|
| [`evidence/c1-acr.txt`](evidence/c1-acr.txt) | `cc-demo:1.0` in the registry, with digest `sha256:8bff3b5d…`, the same one `docker push` printed (both in the file) |
| [`evidence/c2-aci.txt`](evidence/c2-aci.txt) | The container group `Running` with public IP `4.165.207.37`, with the `UserAssigned` identity attached (the same one passed to `--acr-identity` in the create command) |
| [`evidence/c3-request.txt`](evidence/c3-request.txt) | `200` from all three endpoints over the public IP, the matching lines in `az container logs`, and the counter back at 1 after a restart |
| [`evidence/c4-secure-var.txt`](evidence/c4-secure-var.txt) | `GREETING` reads `null` through the control plane, while `PORT`, a plain variable, shows its value |
| [`evidence/c5-cleanup.txt`](evidence/c5-cleanup.txt) | The resource group deleted: `az group exists` returns `false` |

The response to `/` shows the greeting from the secure variable, so the value reached the
process even though `az container show` cannot read it back.

### Decisions

- **Pull authentication: managed identity, not the admin user.** The admin user would put
  a registry password into the container group's definition and into whatever script
  created it. With a user-assigned identity holding `AcrPull` on this one registry, there
  is no secret to leak or rotate, and the role cannot push or delete images. The push used
  the short-lived token from my own `az login`, so no credential exists anywhere in the
  repository.
- **Secure variable for the greeting.** It is not a real secret, but it is the
  configuration value the app reads, so it shows the mechanism: a secure value is set at
  creation and then written only into the container, not returned by the control plane.
  `PORT` stays a plain variable for contrast. A real secret would still be better in Key
  Vault, read with the same managed identity, so that rotating it does not mean recreating
  the container group.
- **No volume in ACI, on purpose.** `/count` writes to `/data` inside the container. The
  evidence shows the count back at 1 after `az container restart`: the ACI filesystem is
  ephemeral. Keeping the count would need an Azure Files share mounted at `/data`, or,
  better, state moved out of the container into a database.

## Before this went to production

Three things would bite this application first. **The web server:** `python app.py` runs
Flask's development server, single-threaded and documented as unsuitable for production;
it should run under a WSGI server such as gunicorn with a few workers, which also means
adding gunicorn to `requirements.txt` and changing `CMD`. **The state:** the counter is
a JSON file on local disk. In ACI it is lost on every restart, and if the app ever ran as
more than one instance each would keep its own count, with a read-modify-write race even
inside one instance. It belongs in Azure Files at the very least, and really in a small
database or Redis with an atomic increment. **The surface:** the container is served
over plain HTTP on a public IP with no health probe; in production it would sit behind
HTTPS (Container Apps or an Application Gateway), with `/healthz` wired to a liveness
probe, and the base image pinned by digest and rebuilt when the base is patched.

## AI use

I used Claude (Anthropic) as an assistant throughout this assignment: to write and review
the Dockerfiles and `.dockerignore`, to run the builds, the local tests and the `az`
commands on my machine, to dig into `docker history` and the container filesystem for
the B1 attribution, and to draft this README from that output. Every number and every
build log quoted here comes from the builds in `evidence/`, run for this submission.

## Sources

- Assignment brief and starter: `fjsuarez/cloud-computing-labs`, `assignment-1/`.
- Docker documentation: multi-stage builds, build cache invalidation, `docker history`.
- Python `venv` and `pip --python` (pip ≥ 22.3) documentation.
- Azure documentation: ACR, ACI (`az container create`, secure environment variables,
  managed identity for ACR pulls).
