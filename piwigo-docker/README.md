# Piwigo docker

An alpine based container to easily deploy piwigo !

## Usage

You can follow the [install guide](https://piwigo.org/guides/install/docker) and the [update guide](https://piwigo.org/guides/update/docker) to get your container setup and up to date. 

Sample `.env` file :

```
piwigo_port=8080
db_user_password=<DatabasePassword>
timezone=<Timezone>
PIWIGO_UID=1000
PIWIGO_GID=1000
PIWIGO_FILES_PATH=/absolute/path/to/piwigo-data/piwigo
PIWIGO_SCRIPTS_PATH=/absolute/path/to/piwigo-data/scripts
PIWIGO_GALLERY_PATHS=/absolute/path/to/galleries,/absolute/path/to/galleries_2025,/absolute/path/to/galleries_2026
PIWIGO_UPLOAD_PATH=/absolute/path/to/upload
```

Users comming from LinuxServer can follow this guide : https://github.com/Piwigo/piwigo-docker/wiki/Migration-Guide-from-the-LinuxServer

⚠️ Don't forget that docker will bypass any firewall rules ⚠️

You can allow only `localhost` or a specific ip by prepending it to `piwigo_port` (eg: `piwigo_port=127.0.0.1:8080`) 

## Advanced options

If you prefer using a `mysql` container instead of `mariadb` edit `compose.yaml` and replace mariadb by mysql (be aware it is case sensitive).

If you want to use an existing MySQL/MariaDB database you already setup, use `compose-nodb.yaml` and rename it `compose.yaml` and create `.env` file without `db_user_password=`.

If you want to install extra packages or run commands before php and nginx start you can create a script in `./piwigo-data/scripts/user.sh`, note that you do not have access to bash but rather ash.  
eg: to install extra dependencies like pandoc `apk add --no-cache pandoc`, available packages are listed at [alpine pkg index](https://pkgs.alpinelinux.org/packages).  

**Note that the script is run as root**.

## Local production clone with `piwigo-upgrade-test.sh`

You can use `piwigo-upgrade-test.sh` to recreate a local copy of production if you have:

- a recent production DB dump (`.sql`, `.sql.gz`, `.bz2`, `.xz`)
- the production Piwigo version
- a local copy of production files/media (themes, plugins, galleries, upload)

### 1. Prepare local folders

```bash
cd /home/koenig/ToolBox/fq-tools/piwigo-docker
mkdir -p piwigo-data/{piwigo,scripts,mysql}
```

### 2. Copy production files locally

Copy your prod Piwigo tree into `./piwigo-data/piwigo/`.
Important directories are:

- `./piwigo-data/piwigo/themes/`
- `./piwigo-data/piwigo/plugins/`
- `./piwigo-data/piwigo/galleries/`
- `./piwigo-data/piwigo/upload/`

Example:

```bash
rsync -a /path/to/prod/piwigo/ ./piwigo-data/piwigo/
```

### 3. Check volume paths used by the script

The script now supports explicit mount path overrides and stores them in `.env`:

- `PIWIGO_FILES_PATH` -> `/var/www/html/piwigo/`
- `PIWIGO_SCRIPTS_PATH` -> `/usr/local/bin/scripts/`
- `PIWIGO_GALLERY_PATHS` -> multiple host paths mounted to `/var/www/html/piwigo/<foldername>/`
- `PIWIGO_UPLOAD_PATH` -> `/var/www/html/piwigo/upload/`

Set them once with CLI options (recommended):

```bash
./piwigo-upgrade-test.sh adjust \
  --files-path /home/koenig/ToolBox/fq-tools/piwigo-docker/piwigo-data/piwigo \
  --scripts-path /home/koenig/ToolBox/fq-tools/piwigo-docker/piwigo-data/scripts \
  --gallery-path /your/current/mountpoint/galleries \
  --gallery-path /your/current/mountpoint/galleries_2025 \
  --gallery-path /your/current/mountpoint/galleries_2026 \
  --upload-path /your/current/mountpoint/upload
```

You can also pass comma-separated paths:

```bash
./piwigo-upgrade-test.sh adjust \
  --gallery-path /path/galleries,/path/galleries_2025,/path/galleries_2026
```

If mount points change later, rerun `adjust` with new `--gallery-path` and/or `--upload-path`.

### 4. Run initialization with dump + version

```bash
./piwigo-upgrade-test.sh init \
  --dump /absolute/path/to/prod_dump.sql.gz \
  --version <prod_piwigo_version> \
  --port 8087 \
  --gallery-path /your/current/mountpoint/galleries \
  --gallery-path /your/current/mountpoint/galleries_2025 \
  --gallery-path /your/current/mountpoint/galleries_2026 \
  --upload-path /your/current/mountpoint/upload
```

Optional: set runtime versions explicitly with `--php` and `--alpine`.

### 5. Open the local site

Use HTTP:

```text
http://localhost:8087
```

After DB import, the script updates `gallery_url` to your local HTTP URL to avoid HTTPS redirect issues.

### 6. Important when re-running `init` or `adjust`

`init`/`adjust` rewrites `compose.yaml` from the script template.  
Do not edit paths only in `compose.yaml`; set them via CLI options above so they persist in `.env`.

## Container Architeture

Two containers :
- Alpine with nginx and php-fpm
- MariaDB

PHP modules are installed with alpine natives packages, php-fpm is running with the same user as nginx.

Container network trafic is internal in the `piwigo-network` bridge.

All persistent data is stored in `./piwigo-data/` :

- `piwigo` piwigo files, when a new version is released, new files will be copied over
- `mysql` database files from the mariaDB/mysql
- `scripts` allow user to sideload dependencies and other files outside of piwigo
