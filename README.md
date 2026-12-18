# fq-toolbox

Scripts for managing, hosting, and repairing FQ.

## `python/rename.py`

Renames JPG/PNG files into a normalized timestamp format and copies (or moves) them to a target folder.

### Usage

```bash
python python/rename.py <source_folder> <target_folder> [suffix] [--format <strftime>] [--move]
```

### Examples

Copy files and append default suffix (`x_koenig`):

```bash
python python/rename.py /data/incoming /data/prepared
```

Copy files with a custom suffix:

```bash
python python/rename.py /data/incoming /data/prepared summer_trip
```

Move files instead of copying:

```bash
python python/rename.py /data/incoming /data/prepared summer_trip --move
```

Use a custom timestamp output format:

```bash
python python/rename.py /data/incoming /data/prepared summer_trip --format "%Y-%m-%d_%H-%M-%S"
```

## `python/heic.py`

Converts HEIC files to PNG and names outputs with EXIF capture time (fallback: file modification time).

### Usage

```bash
python python/heic.py <input_folder> <output_folder> [--pattern <glob>]
```

### Examples

Convert uppercase `.HEIC` files:

```bash
python python/heic.py /data/heic /data/png
```

Convert all lowercase `.heic` files:

```bash
python python/heic.py /data/heic /data/png --pattern "*.heic"
```

## `python/copy_fq.py`

Copies year-specific album folders from the photo database to a local destination or to mounted FQ gallery paths.

### Usage

```bash
python python/copy_fq.py --source <source> --destination <destination> --year <year> [--postfix <suffix>] [--allow-copy] [--fq]
```

### Examples

Dry run local copy (no files are copied):

```bash
python python/copy_fq.py \
  --source /media/koenig/sulfur/PhotoDatabase/ \
  --destination /media/koenig/sulfur/freundesquadrat/picture_galleries/galleries_2026/ \
  --year 2026 \
  --postfix _fq
```

Perform local copy:

```bash
python python/copy_fq.py \
  --source /media/koenig/sulfur/PhotoDatabase/ \
  --destination /media/koenig/sulfur/freundesquadrat/picture_galleries/galleries_2026/ \
  --year 2026 \
  --postfix _fq \
  --allow-copy
```

Copy to mounted FQ target paths:

```bash
python python/copy_fq.py \
  --source /media/koenig/sulfur/PhotoDatabase/ \
  --year 2026 \
  --allow-copy \
  --fq
```

## `bash/fq_backup.sh`

`fq_backup.sh` is a shell helper around Restic + Scaleway S3-style storage.
It manages environment variables for a selected backup year and provides helper
commands (`init`, folder listing, storage-class listing, billing, cleanup).

### What it expects

1. `restic` installed
2. `rclone` installed
3. `jq` installed (for `--list-storage-class`)
4. `scw` CLI installed (for `--show-scaleway-bill`)
5. An `rclone` remote named `scwfq` configured

### 1. Create your config from `bash/example_config.sh`

Create a local config file (do **not** commit secrets):

```bash
cp ./bash/example_config.sh ./bash/my_config.sh
```

Edit `./bash/my_config.sh` and set:

- `RESTIC_PACK_SIZE`
- `RESTIC_PASSWORD`
- `RESTIC_REPOSITORY` (base value; will be overwritten by `--set-year`)
- `AWS_ACCESS_KEY_ID`
- `AWS_SECRET_ACCESS_KEY`
- `FQ_S3_BACKUP_PATH` (for example: `backup_partition/first`)

### 2. Important: always **source** the script

Use `. ./bash/fq_backup.sh ...` (or `source ...`), not `bash fq_backup.sh ...`.

Reason: the script exports/unsets variables in your current shell.

### 3. Load config in your current shell

```bash
. ./bash/fq_backup.sh --load-config=./bash/my_config.sh
```

### 4. Set working year (required for most operations)

```bash
. ./bash/fq_backup.sh --set-year=2026
```

This sets:

- `FQ_YEAR=2026`
- `RESTIC_REPOSITORY=s3:https://s3.fr-par.scw.cloud/$FQ_S3_BACKUP_PATH/2026`

### 5. Show current effective setup

```bash
. ./bash/fq_backup.sh --show
```

### 6. Initialize the Restic repository (first time per year/path)

```bash
. ./bash/fq_backup.sh --init
```

### 7. List available backup folders in S3 path

```bash
. ./bash/fq_backup.sh --list-folders
# shorthand:
. ./bash/fq_backup.sh lf
```

### 8. List storage class/tier of uploaded objects

```bash
. ./bash/fq_backup.sh --list-storage-class
# shorthand:
. ./bash/fq_backup.sh lsc
```

### 9. Show Scaleway billing consumption

```bash
. ./bash/fq_backup.sh --show-scaleway-bill
# shorthand:
. ./bash/fq_backup.sh bill
```

### 10. Reset all backup-related environment variables

```bash
. ./bash/fq_backup.sh --unset
```

This unsets:

- `FQ_YEAR`
- `RESTIC_PACK_SIZE`
- `RESTIC_PASSWORD`
- `FQ_S3_BACKUP_PATH`
- `RESTIC_REPOSITORY`
- `AWS_ACCESS_KEY_ID`
- `AWS_SECRET_ACCESS_KEY`

### Typical CLI session

```bash
cd /home/koenig/ToolBox/fq-tools/fq-toolbox

# 1) Load credentials/config
. ./bash/fq_backup.sh --load-config=./bash/my_config.sh

# 2) Select year
. ./bash/fq_backup.sh --set-year=2026

# 3) Validate current values
. ./bash/fq_backup.sh --show

# 4) First-time init if needed
. ./bash/fq_backup.sh --init

# 5) Inspect remote structure/classes
. ./bash/fq_backup.sh --list-folders
. ./bash/fq_backup.sh --list-storage-class

# 6) Cleanup shell variables when done
. ./bash/fq_backup.sh --unset
```

### Troubleshooting

- **“Specify a year / Run --set-year=XXXX beforehand”**  
  Run `--set-year` in the same shell session after `--load-config`.

- **“Load your configuration file ... first”**  
  Your config was not sourced or `FQ_S3_BACKUP_PATH` is missing.

- **Command not found (`restic`, `rclone`, `jq`, `scw`)**  
  Install missing CLI tools and retry in a fresh shell.

## `bash/fq_restic.sh`

Local Restic environment setup helper for year-based repositories.

### Local config (not committed)

Create your local defaults file first:

```bash
cp ./bash/fq_restic_config.example.sh ./bash/fq_restic_config.sh
```

`fq_restic_config.sh` is ignored by git.  
`fq_restic.sh` loads this file automatically (or uses `$FQ_RESTIC_CONFIG_FILE` if set).

### Setup command (task 1)

Always run with `source` so exports stay in your shell:

```bash
source ./bash/fq_restic.sh init --year 2026
```

Initialize a clean yearly Restic repository:

```bash
source ./bash/fq_restic.sh init-repo --year 2027
```

Run incremental backup (after `init`):

```bash
source ./bash/fq_restic.sh backup
```

By default this backs up:

- `$PHOTO_PATH/$YEAR`

Override source path if needed:

```bash
source ./bash/fq_restic.sh backup --source /media/koenig/sulfur/PhotoDatabase/2026
```

List all snapshots:

```bash
source ./bash/fq_restic.sh snapshots
```

Inspect one snapshot by ID:

```bash
source ./bash/fq_restic.sh snapshot --id <snapshot-id>
```

Inspect one snapshot and list included files:

```bash
source ./bash/fq_restic.sh snapshot --id <snapshot-id> --files
```

Restore full snapshot to a target folder:

```bash
source ./bash/fq_restic.sh restore --id <snapshot-id> --target /tmp/restore-all
```

Restore selected subfolders (relative to `$PHOTO_PATH/$YEAR`):

```bash
source ./bash/fq_restic.sh restore \
  --id <snapshot-id> \
  --target /tmp/restore-partial \
  --subpath Event_A \
  --subpath Event_B
```

Restore selected absolute snapshot paths:

```bash
source ./bash/fq_restic.sh restore \
  --id <snapshot-id> \
  --target /tmp/restore-partial \
  --path /media/koenig/sulfur/PhotoDatabase/2026/Event_A \
  --path /media/koenig/sulfur/PhotoDatabase/2026/Event_B
```

This sets:

- `YEAR`
- `BACKUP_DISK_PATH`
- `PHOTO_PATH`
- `BACKUP_ROOT`
- `RESTIC_PASSWORD` (default: `nopassword`)
- `RESTIC_REPOSITORY` (default: `<backup-disk>/_backup_restic/<YEAR>`)

### Path overrides

```bash
source ./bash/fq_restic.sh init \
  --year 2026 \
  --backup-disk-path /media/koenig/Seagate\ Expansion\ Drive \
  --photo-path "/media/koenig/sulfur/PhotoDatabase" \
  --backup-root /media/koenig/Seagate\ Expansion\ Drive/_backup_restic \
  --password "nopassword"
```
