#!/usr/bin/env bash

# Copy this file to fq_restic_config.sh and customize values for your machine.
# This example file is safe to commit; fq_restic_config.sh should stay local.
# cp ./bash/fq_restic_config.example.sh ./bash/fq_restic_config.sh
export DEFAULT_BACKUP_DISK_PATH=/path/to/your/backup/disk
export DEFAULT_PHOTO_PATH=/path/to/your/photo/database
export DEFAULT_RESTIC_PASSWORD=<apassword>
export DEFAULT_BACKUP_ROOT_SUFFIX="_backup_restic"
