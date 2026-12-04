# AGENTS.md — LocalStack Docker Environment

> This document describes the architecture and configuration of the `localstack` homelab Docker environment, managed via [Komodo](https://komo.do). It is intended as a reference for AI coding agents, Komodo automation, and human operators.

---

## Overview

`localstack` is a self-hosted homelab stack of Docker Compose services running on a home server. All services are orchestrated and deployed via **Komodo**, which manages deployments from this Git repository. The stack is segmented into four independent stacks, each living in its own subdirectory with its own `docker-compose.yml`.

```
localstack/
├── caddy/          # Reverse proxy + TLS termination
├── jellyfin/       # Media server
├── minecraft/      # Minecraft Bedrock game servers
└── obsidian/       # Obsidian LiveSync / remote notes access
```

---

## Networking Architecture

All services participate in a shared **macvlan** network named `main_vlan`. Each service is assigned a **static IP** within the `10.10.10.0/24` subnet, allowing direct LAN-level routing without relying on Docker's internal NAT.

| IP Address      | Service                          |
|-----------------|----------------------------------|
| `10.10.10.1`    | Router / gateway                 |
| `10.10.10.8`    | NAS (Synology — NFS + HTTP)      |
| `10.10.10.161`  | Caddy (reverse proxy)            |
| `10.10.10.162`  | Jellyfin (media)                 |
| `10.10.10.163`  | Immich (external, not in repo)   |
| `10.10.10.164`  | Obsidian                         |
| `10.10.10.165`  | Minecraft Survival               |
| `10.10.10.166`  | Minecraft Creative               |

> [!NOTE]
> `main_vlan` is declared as `external: true` in every stack. It must be created once on the host before any stack is deployed. Caddy also attaches to `komodo_default` (the Komodo management network) so Komodo can be reverse-proxied by name (`komodo-core-1:9120`).

---

## Stacks

### 1. Caddy — Reverse Proxy & TLS

**Path:** [`caddy/`](caddy/)
**Komodo Stack Name (suggested):** `caddy`

Caddy acts as the single ingress point for all web traffic. It terminates HTTPS using **Cloudflare DNS-01 challenge** (no open inbound ports required) via the `caddy-cloudflare` custom build.

**Image:** `ghcr.io/caddybuilds/caddy-cloudflare:2.10.2`

**Ports:**
| Host | Container | Protocol |
|------|-----------|----------|
| 80   | 80        | TCP      |
| 443  | 443       | TCP      |
| 443  | 443       | UDP (QUIC/HTTP3) |

**Environment Variables (required in Komodo):**
| Variable        | Description                                      |
|-----------------|--------------------------------------------------|
| `CF_API_TOKEN`  | Cloudflare API token with DNS edit permissions   |
| `DOMAIN`        | Root domain (e.g. `home.example.com`)            |
| `EMAIL`         | ACME/Let's Encrypt registration email            |

**Volumes:**
| Name           | Purpose                      |
|----------------|------------------------------|
| `caddy_data`   | TLS certificates & ACME data |
| `caddy_config` | Caddy runtime config cache   |
| `./Caddyfile`  | Main routing config (bind mount) |

**Routing (from [`caddy/Caddyfile`](caddy/Caddyfile)):**

All routes are served under `*.{$DOMAIN}` as a wildcard cert:

| Subdomain    | Backend                          | Notes                         |
|--------------|----------------------------------|-------------------------------|
| `jellyfin`   | `10.10.10.162:8096`              |                               |
| `komodo`     | `komodo-core-1:9120`             | Resolved via `komodo_default` network |
| `immich`     | `10.10.10.163`                   | External service              |
| `storage`    | `10.10.10.8:5000`                | NAS web UI                    |
| `router`     | `10.10.10.1:443`                 | Router admin (TLS skip verify)|
| `notes`      | `10.10.10.162:3001`              | Obsidian (TLS skip verify)    |

Any unmatched host is `abort`ed (no default fallback).

**Networks:** `main_vlan` (static `10.10.10.161`) + `komodo_default`

---

### 2. Jellyfin — Media Server

**Path:** [`jellyfin/`](jellyfin/)
**Komodo Stack Name (suggested):** `jellyfin`

Jellyfin is the self-hosted media streaming server. It mounts media libraries from a **Synology NAS via NFS**.

**Image:** `jellyfin/jellyfin` (latest)

**Ports:**
| Host  | Container | Protocol | Purpose             |
|-------|-----------|----------|---------------------|
| 8096  | 8096      | TCP      | Web UI / API        |
| 7359  | 7359      | UDP      | Local discovery     |

**NFS Volumes (from NAS at `10.10.10.8`):**
| Volume Name                  | NFS Path                        | Mount in Container |
|------------------------------|---------------------------------|--------------------|
| `jellyfin_media_nas_kids`    | `/volume1/video/Kids Movies`    | `/media_kids`      |
| `jellyfin_media_nas_movies`  | `/volume1/video/Movies`         | `/media_movies`    |

**External Volumes (must exist before deploy):**
| Name              | Purpose                |
|-------------------|------------------------|
| `jellyfin_config` | Jellyfin configuration |
| `jellyfin_cache`  | Transcoding cache      |

**Networks:** `main_vlan` (static `10.10.10.162`)

> [!IMPORTANT]
> `jellyfin_config` and `jellyfin_cache` are declared `external: true`. Create them manually on the host with `docker volume create jellyfin_config` and `docker volume create jellyfin_cache` before first deploy.

---

### 3. Minecraft — Bedrock Game Servers

**Path:** [`minecraft/`](minecraft/)
**Komodo Stack Name (suggested):** `minecraft`
**Compose Project Name:** `minecraft`

Two Minecraft Bedrock Edition servers run in the same stack — one survival, one creative — for a family server named **RoseCRAFT**.

**Image:** `itzg/minecraft-bedrock-server` (both services)

| Service              | IP              | Port            | Gamemode |
|----------------------|-----------------|-----------------|----------|
| `minecraft-survival` | `10.10.10.165`  | `19132/udp`     | Survival |
| `minecraft-creative` | `10.10.10.166`  | `19132/udp`     | Creative |

**Shared Environment Config:**
| Variable                          | Value                        |
|-----------------------------------|------------------------------|
| `EULA`                            | `TRUE`                       |
| `TZ`                              | `Australia/Brisbane`         |
| `ALLOW_CHEATS`                    | `true`                       |
| `DEFAULT_PLAYER_PERMISSION_LEVEL` | `operator`                   |
| `OPS`                             | `2535426893255087,2535435956507253` |

**External Volumes (must exist before deploy):**
| Compose Volume   | External Name            | Purpose              |
|------------------|--------------------------|----------------------|
| `data-survival`  | `minecraft_survival_seed`| Survival world data  |
| `data-creative`  | `minecraft_creative`     | Creative world data  |

**Networks:** `main_vlan` (separate static IPs per server)

> [!NOTE]
> Both services use `stdin_open: true` and `tty: true` to allow console access (e.g. via `docker attach` or Komodo's terminal). The survival server has a fixed `LEVEL_SEED` for world reproducibility.

---

### 4. Obsidian — Remote Notes Access

**Path:** [`obsidian/`](obsidian/)
**Komodo Stack Name (suggested):** `obsidian`

Runs the LinuxServer Obsidian container, providing a browser-based KasmVNC desktop for accessing Obsidian notes remotely. Vault data is stored on the **NAS via NFS**.

**Image:** `ghcr.io/linuxserver/obsidian:latest`

**Ports:**
| Host  | Container | Purpose             |
|-------|-----------|---------------------|
| 3421  | 3000      | HTTP KasmVNC        |
| 3427  | 3001      | HTTPS KasmVNC       |

**Environment Variables (required in Komodo):**
| Variable         | Description                        |
|------------------|------------------------------------|
| `ADMIN_PASSWORD` | Web UI login password              |
| `TZ`             | `Australia/Brisbane` (hardcoded)   |

**NFS Volume (from NAS at `10.10.10.8`):**
| Volume Name        | NFS Path          | Notes                        |
|--------------------|-------------------|------------------------------|
| `obsidian_storage` | `/volume2/Obsidian` | Config + vault data on NAS |

**Networks:** `main_vlan` (static `10.10.10.164`)

> [!WARNING]
> The Obsidian container uses `seccomp:unconfined` and `no-new-privileges:false` — required for Electron/Chromium to run inside a container. Ensure the host security policy permits this.

---

## Komodo Deployment Guide

### Prerequisites

Before deploying any stack in Komodo, ensure the following exist on the **Docker host**:

1. **macvlan network:**
   ```bash
   docker network create \
     -d macvlan \
     --subnet=10.10.10.0/24 \
     --gateway=10.10.10.1 \
     -o parent=eth0 \
     main_vlan
   ```

2. **Komodo network** (created automatically by Komodo core, but must exist before Caddy is deployed):
   ```bash
   # Verify it exists
   docker network ls | grep komodo_default
   ```

3. **External volumes for Jellyfin:**
   ```bash
   docker volume create jellyfin_config
   docker volume create jellyfin_cache
   ```

4. **External volumes for Minecraft:**
   ```bash
   docker volume create minecraft_survival_seed
   docker volume create minecraft_creative
   ```

### Komodo Stack Configuration

Each subdirectory maps to one Komodo **Stack**. Configure each stack in Komodo pointing to this repository with the relevant subdirectory as the compose file root.

| Stack Name  | Repo Path      | Environment Secrets Needed              |
|-------------|----------------|-----------------------------------------|
| `caddy`     | `caddy/`       | `CF_API_TOKEN`, `DOMAIN`, `EMAIL`       |
| `jellyfin`  | `jellyfin/`    | *(none — NFS options are hardcoded)*    |
| `minecraft` | `minecraft/`   | *(none — all config is in compose file)*|
| `obsidian`  | `obsidian/`    | `ADMIN_PASSWORD`                        |

> [!TIP]
> Set environment secrets in Komodo's **Secret Store** and reference them with `$VAR_NAME` syntax in your stack environment configuration. Avoid committing `.env` files to this repository.

### Recommended Deployment Order

Deploy in this order to avoid dependency failures:

```
1. jellyfin      (no dependencies on other stacks)
2. obsidian      (no dependencies on other stacks)
3. minecraft     (no dependencies on other stacks)
4. caddy         (depends on komodo_default existing, proxies all above)
```

---

## External Services Referenced (Not in This Repo)

| Service  | IP / Hostname     | Notes                                          |
|----------|-------------------|------------------------------------------------|
| Komodo   | `komodo-core-1`   | Komodo orchestrator, on `komodo_default` net   |
| Immich   | `10.10.10.163`    | Photo management (separate host/stack)         |
| NAS      | `10.10.10.8`      | Synology NAS — NFS shares + DSM web UI         |
| Router   | `10.10.10.1`      | Network gateway / admin UI                     |

---

## Git Branches

| Branch     | Purpose                              |
|------------|--------------------------------------|
| `master`   | Primary production branch            |
| `obsidian` | Experimental / Obsidian-specific work|

---

*Generated by Antigravity — last updated 2026-10-15*
