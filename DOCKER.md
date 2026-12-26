# Running Errbit beside the prod Sidekiq host

This image starts fully configured from its environment: the admin account, the
app(s) with their API keys, and their notification settings are all applied at
boot, so a clean host needs no setup UI and no clicking through.

The two services in `docker-compose.yml` are Errbit and MongoDB. They run as
their own compose project (`errbit`) on their own network, next to whatever
else the host runs (the prod Sidekiq's `background.yml.j2` is a separate
compose file and is not modified by this one). The only host port this project
publishes is the HTTP port below; no Sidekiq container's address, logging or
restart policy is touched.

## Start, stop and upgrade

```bash
cp .env.default .env          # then fill in the secrets below
sed -i "s/^SECRET_KEY_BASE=.*/SECRET_KEY_BASE=$(openssl rand -hex 64)/" .env
docker compose up -d --build  # start (builds the image; .env stays out of the image)
docker compose ps             # check both services are healthy
docker compose logs -f errbit # follow Errbit's log
docker compose stop           # stop both services
docker compose down           # stop and remove the containers (the data volume stays)
docker compose up -d --build  # upgrade: pull the new source, then rebuild and restart
```

`.env.default` ships a *public* `SECRET_KEY_BASE`; the `sed` line above replaces
it with a fresh one. The entrypoint refuses to start the web server while
`SECRET_KEY_BASE` is unset or still equals the value in `.env.default`.

## TLS and the public hostname

`ERRBIT_HTTP_PORT` serves plain HTTP and must sit behind a TLS-terminating
reverse proxy that serves the public hostname (`ERRBIT_HOST`) for both the UI
and notice intake. The app assumes it is behind TLS: cookies are `Secure`, so a
browser will not keep a session over plain HTTP from anywhere but `localhost`.
Thruster's own TLS (`THRUSTER_TLS_DOMAIN`) is not supported with this compose
file: it redirects HTTP to port 443, which is not published, and airbrake-ruby
does not follow redirects, so notices would be dropped.

Data is kept in the named volume `errbit_mongodb_data` (mounted at MongoDB's
`/data/db`). It survives `docker compose down`, a container restart and a host
reboot; `docker compose down -v` is what deletes it. A host reboot keeps Errbit
up only when the Docker daemon is enabled to start on boot
(`systemctl enable docker`).

## Resource caps

The compose file caps each container at **1 GiB** of memory (`mem_limit: 1g`),
and MongoDB's WiredTiger cache at **0.25 GiB**
(`--wiredTigerCacheSizeGB 0.25`). Two containers, so the pair is capped at
**2 GiB**. Both are stated in `docker-compose.yml` and are what the ticket asks
the README to name.

## Provisioning from the environment

On start the entrypoint waits for MongoDB, then runs `rails errbit:bootstrap`
(`db:seed` + `db:mongoid:create_indexes`) before the web server takes traffic.
Both are idempotent: a restart updates the same app and admin in place.

### `ERRBIT_APPS`

A JSON array of the apps Errbit should have. Each entry is applied on every
boot; an existing app is matched by `api_key` (or by `name` when no app has that
key) and updated, never duplicated. A rename in the UI is therefore reverted to
the entry's `name` on the next boot, and changing `name` in `.env` while keeping
the key renames the same app.

```json
[
  {
    "name": "Vanlo",
    "api_key": "the-errbit-api-key-airbrake-ruby-sends",
    "notify_on_errs": true,
    "email_at_notices": [1, 10, 100],
    "notification_service": {
      "url": "https://beta.vanlo.com/airbrake_events?token=the-whsec",
      "notify_at_notices": [1]
    },
    "watchers": ["backend@example.com"]
  }
]
```

| Key | Meaning |
| --- | --- |
| `name` | The app's name in Errbit. Required; the matching key when `api_key` is omitted or matches no app. |
| `api_key` | The API key airbrake-ruby sends. Omit to let Errbit generate one (printed in the log). |
| `notify_on_errs` | Whether Errbit emails watchers on a new notice. |
| `email_at_notices` | Notice counts at which to email, e.g. `[1, 10, 100]`. Used only when `ERRBIT_PER_APP_EMAIL_AT_NOTICES=true`; otherwise the global `ERRBIT_EMAIL_AT_NOTICES` applies. |
| `notification_service` | A webhook Errbit posts to on a notice. `url` is the receiver; `notify_at_notices` defaults to `[1]`: a problem's first notice posts, and so does a recurrence after it was resolved; other repeats do not, as with Airbrake's webhook. Applied only where `ERRBIT_PER_APP_NOTIFY_AT_NOTICES=true`, else the global `ERRBIT_NOTIFY_AT_NOTICES` applies. |
| `watchers` | Email addresses that receive notifications for this app. |

Provisioning is additive: watchers are added but never removed, and a key
omitted from an entry keeps what is stored. Treat the environment as the source
of truth for the fields you set there; editing those same fields in the UI means
the next boot re-applies the environment.

## Copying Airbrake's history (VLO-2195)

`errbit:migrate_airbrake` copies every Airbrake group and the notices its API
still serves into the app named by `ERRBIT_APP_NAME` (default `Vanlo`). Each
group's fingerprint is computed with the app's own fingerprinter, so a notice the
backend sends afterwards joins the migrated group. The task is idempotent: a
rerun copies only what is missing and prints groups and notices copied/skipped.
It also brings the fingerprints of already copied groups up to date.

Two more counts show how close Errbit's grouping is to Airbrake's, and the log
names the groups behind them:

- **split**: groups whose retained notices have more than one fingerprint.
- **sharing a fingerprint**: groups with a fingerprint that another problem holds.
  A later notice with that fingerprint joins the other problem.

```bash
ERRBIT_APP_NAME=Vanlo \
AIRBRAKE_API_TOKEN=the-user-token \
AIRBRAKE_PROJECT_ID=212519 \
bin/rails errbit:migrate_airbrake
```

`AIRBRAKE_API_URL` defaults to `https://api.airbrake.io`. Run it from a host that
can reach the Airbrake API (the bastion, where the tracked `airbrake` skill runs).

The admin account is created from `ERRBIT_ADMIN_USER`, `ERRBIT_ADMIN_EMAIL` and
`ERRBIT_ADMIN_PASSWORD`. While `ERRBIT_ADMIN_PASSWORD` is set, each boot
re-applies it: a password changed in the UI is replaced at the next restart or
upgrade, so change it in `.env` instead (or remove the variable after the first
boot to manage the password in the UI). The password is rewritten only when it
differs from the stored one, so an unchanged value does not sign the admin out.
When the variable is unset, the password is generated and printed once, at
creation, and never reset.

## Environment variables

Environment variables are read from the container's environment. `.env` is
passed in by compose (`env_file`); for a bare `docker run`, pass
`--env-file .env`. Values not set fall back to `.env.default` or the app's
defaults. The full upstream reference is `docs/configuration.md`.

### Image and provisioning

| Variable | Purpose |
| --- | --- |
| `ERRBIT_APPS` | JSON array of apps to provision at boot (see above). |
| `ERRBIT_ADMIN_USER` | Initial admin username. |
| `ERRBIT_ADMIN_EMAIL` | Initial admin email. |
| `ERRBIT_ADMIN_PASSWORD` | Admin password, re-applied on each boot while set (generated and printed once when unset at creation). |
| `ERRBIT_SKIP_BOOTSTRAP` | `1` starts the server without running the bootstrap. |
| `ERRBIT_MONGO_WAIT_SECONDS` | Seconds to wait for MongoDB before giving up (default `60`). |
| `ERRBIT_HTTP_PORT` | Host port the UI is published on (compose only, default `8080`). |
| `ERRBIT_TAG` | Image tag to build/pull (compose only, default `latest`). |

### Rails, Puma and Thruster

| Variable | Purpose |
| --- | --- |
| `RAILS_ENV` | `production` in the container. |
| `RAILS_LOG_LEVEL` | Log level in production (default `info`). |
| `SECRET_KEY_BASE` | Secret for signed cookies. Required; the server refuses to start on the public value shipped in `.env.default`. |
| `RAILS_MAX_THREADS` | Puma threads (default `3`; the Errbit team suggests `2`). |
| `WEB_CONCURRENCY` | Puma workers (only if you customize the Puma config). |
| `PORT` | Port Puma listens on (the image serves through Thruster on `80`). |
| `THRUSTER_TLS_DOMAIN` | Not supported with this compose file; terminate TLS in a reverse proxy (see above). |

### Database

| Variable | Purpose |
| --- | --- |
| `MONGO_URL` | MongoDB connection URI. Also accepted as `MONGODB_URI`, `MONGOLAB_URI`, `MONGOHQ_URL` or `MONGODB_URL` (the first set wins). The compose file sets it to the bundled `mongo` service; change it there for an external MongoDB. |

### Errbit behaviour

| Variable | Purpose |
| --- | --- |
| `ERRBIT_HOST` | Hostname used to build links back to Errbit. |
| `ERRBIT_CONFIRM_ERR_ACTIONS` | Confirm destructive error actions. |
| `CONFIRM_RESOLVE_ERR` | Confirm resolve actions. |
| `ERRBIT_USER_HAS_USERNAME` | Require a username on users. |
| `ERRBIT_USE_GRAVATAR` | Use Gravatar for avatars. |
| `ERRBIT_GRAVATAR_DEFAULT` | Gravatar default image. |
| `ERRBIT_DISABLE_FORCE_SSL` | Do not force SSL. |
| `ALLOW_COMMENTS_WITH_ISSUE_TRACKER` | Allow comments when an issue tracker is configured. |
| `ERRBIT_LOG_LOCATION` | `STDOUT` for container logging. |
| `ERRBIT_PROBLEM_DESTROY_AFTER_DAYS` | Destroy resolved problems older than this. |
| `DEVISE_MODULES` | Devise modules to enable. |

### Email notifications

| Variable | Purpose |
| --- | --- |
| `ERRBIT_EMAIL_FROM` | From address for notification mail. |
| `ERRBIT_EMAIL_AT_NOTICES` | Default notice counts that trigger an email. |
| `ERRBIT_PER_APP_EMAIL_AT_NOTICES` | Allow per-app notice counts. |
| `ERRBIT_NOTIFY_AT_NOTICES` | Notice counts at which the notification service (the webhook) posts; `0` means every notice. The compose file sets `[1]`, overriding `.env.default`'s `[0]`; change it there. |
| `ERRBIT_PER_APP_NOTIFY_AT_NOTICES` | Allow per-app notification thresholds. |
| `EMAIL_DELIVERY_METHOD` | `smtp` or `sendmail`. |
| `SMTP_SERVER` | SMTP host. |
| `SMTP_PORT` | SMTP port. |
| `SMTP_AUTHENTICATION` | SMTP auth type. |
| `SMTP_ENABLE_STARTTLS_AUTO` | Use STARTTLS. |
| `SMTP_OPENSSL_VERIFY_MODE` | OpenSSL verify mode. |
| `SMTP_USERNAME` / `SENDGRID_USERNAME` | SMTP username. |
| `SMTP_PASSWORD` / `SENDGRID_PASSWORD` | SMTP password. |
| `SMTP_DOMAIN` / `SENDGRID_DOMAIN` | SMTP HELO domain. |
| `SENDMAIL_LOCATION` | `sendmail` binary path. |
| `SENDMAIL_ARGUMENTS` | Arguments for sendmail. |

### Sign-in providers

| Variable | Purpose |
| --- | --- |
| `GITHUB_AUTHENTICATION` | Enable GitHub sign-in. |
| `GITHUB_CLIENT_ID` | GitHub OAuth app client id. |
| `GITHUB_SECRET` | GitHub OAuth app secret. |
| `GITHUB_ORG_ID` | Numeric id of the GitHub org whose members may sign in. Membership is checked on every GitHub sign-in, so leaving the org removes access; a member's first sign-in also creates their account. |
| `GITHUB_ACCESS_SCOPE` | GitHub OAuth scopes. With `GITHUB_ORG_ID` set it must include `read:org` (e.g. `[repo,read:org,user:email]`; `repo` is what lets users create GitHub issues), or every GitHub sign-in is refused. |
| `GITHUB_URL` | GitHub base URL. |
| `GITHUB_API_URL` | GitHub API URL. |
| `GITHUB_SITE_TITLE` | Label for the GitHub sign-in button. |
| `GOOGLE_AUTHENTICATION` | Enable Google sign-in. |
| `GOOGLE_AUTO_PROVISION` | Create users on first Google sign-in. |
| `GOOGLE_CLIENT_ID` | Google OAuth client id. |
| `GOOGLE_SECRET` | Google OAuth client secret. |
| `GOOGLE_REDIRECT_URI` | Google OAuth redirect URI. |
| `GOOGLE_AUTHORIZED_DOMAINS` | Restrict Google sign-in to these domains. |
| `GOOGLE_SITE_TITLE` | Label for the Google sign-in button. |
