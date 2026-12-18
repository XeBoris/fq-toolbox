import os
import shutil
import argparse

fpath = "/media/koenig/Indium/PhotoDatabase/"
# dpath = "/media/koenig/Indium/freundesquadrat/picture_galleries/galleries/"
dpath = "/media/koenig/Indium/test"

"""
python copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries/ --year 2024 --postfix _fq --allow-copy --fq
--fq: copy to fq via ssh. The path to this folder is hardcoded (!) and it needs a mount before: fq_fuse_mount command!
--postfix: assume that folders in source-dir/year/ coming with this postfix (_fq) in order to be identified for copying to ssh or local location
--allow-copy: Enable copy, otherwise dryrun

how to:
1) Do two steps: First dry-run, then copy to local fq destination:

```bash OUTDATED
python main.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries/ --year 2024 --postfix _fq

python /home/koenig/ToolBox/basicscripts/copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries_2025/ --year 2025 --postfix _fq
```

```bash TAKE THIS
outdated:
python main.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries/ --year 2024 --postfix _fq --allow-copy
python /home/koenig/ToolBox/basicscripts/copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries_2025/ --year 2025 --postfix _fq --allow-copy
python /home/koenig/ToolBox/basicscripts/copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries_2026/ --year 2026 --postfix _fq --allow-copy

latest:
python /home/koenig/ToolBox/fq-tools/fq-toolbox/python/copy_fq.py --source /media/koenig/sulfur/PhotoDatabase/ --destination /media/koenig/sulfur/freundesquadrat/picture_galleries/galleries_2026/ --year 2026 --postfix _fq --allow-copy

```

2) Do two steps: First dry-run, then copy to fuse location of fq:

```bash
python main.py --source /media/koenig/Indium/PhotoDatabase/ --destination /media/koenig/Indium/freundesquadrat/picture_galleries/galleries/ --year 2024 --postfix _fq --fq
```

```bash
Outdated:
python /home/koenig/ToolBox/basicscripts/copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --fq --year 2025 --allow-copy
python /home/koenig/ToolBox/basicscripts/copy_fq.py --source /media/koenig/Indium/PhotoDatabase/ --fq --year 2026 --allow-copy

python /home/koenig/ToolBox/fq-tools/fq-toolbox/python/copy_fq.py --source /media/koenig/sulfur/PhotoDatabase/ --fq --year 2026 --allow-copy
```

Start process to register photos!
"""



def list_folders(path, postfix=None):
    """Scan path recursively and collect album folders, optionally filtered by postfix."""
    folders = []
    for root, dirs, files in os.walk(path):
        for name in dirs:
            if postfix is None or name.endswith(postfix):
                k = {"album_name": root.split("/")[-1],
                     "album_user": name,
                     "path": root}
                folders.append(k)
    return folders

def arg_parser():
    """Build and parse CLI arguments for local/FQ album copy operations."""
    parser = argparse.ArgumentParser(description='Copy folders from source to destination')
    parser.add_argument('--fq', dest="fq", action="store_true", help='SCP to freundesquadrat')
    parser.add_argument('--source', type=str, help='Source path',
                         default="/media/koenig/Indium/PhotoDatabase/",
                        dest="source")
    parser.add_argument('--destination', type=str, help='Destination path',
                        dest="destination",
                         default="/media/koenig/Indium/freundesquadrat/picture_galleries/galleries/")
    parser.add_argument('--year', dest="year", type=str, help='Year to copy')
    parser.add_argument('--postfix', dest="postfix", type=str, help='Postfix to filter folders',
                         default="_fq")
    parser.add_argument('--allow-copy', dest="allow_copy", action="store_true", help='Enable copy!')
    return parser.parse_args()

#ssh300006825@ngcobalt358 /home/sites/site100037965/web/piwigo_prod/galleries

def copy_local(dpath, f, year, allow_copy=False, postfix=None):
    """Copy discovered album folders into destination/year or print dry-run actions."""

    # copy to destination
    dest_path = os.path.join(dpath, year)
    if not os.path.exists(dest_path):
        if allow_copy:
            os.makedirs(dest_path)
        else:
            print(f"[DRY RUN] Would create directory: {dest_path}")
    

    for k in f:
        dest = os.path.join(dest_path, k["album_name"])
        
        # Determine target path early
        k_from = os.path.join(k["path"], k["album_user"])
        k_to = os.path.join(dest, k["album_user"])
        if postfix is not None:
            k_to = k_to.replace(postfix, "")

        # Check if destination exists
        if os.path.exists(k_to):
            print(f"Destination {k_to} already exists. Skipping.")
            continue

        if allow_copy:
            # 2. Only create the specific album directory if copying is enabled
            if not os.path.exists(dest):
                os.makedirs(dest)
            
            print(f"Copying {k_from} to {k_to}")
            shutil.copytree(k_from, k_to)
        else:
            # 3. Just log the intention during dry run
            print(f"[DRY RUN] Would create directory: {dest}")
            print(f"[DRY RUN] Would copy {k_from} to {k_to}")




def main():
    """Resolve copy mode and execute folder scan plus copy workflow."""
    # year = "2024"

    args = arg_parser()

    year = args.year
    if year is None:
        print("Please provide a year")
        exit()
    if args.destination is not None:
        dpath = args.destination
    if args.source is not None:
        fpath = args.source
    postfix = args.postfix
    allow_copy = args.allow_copy
    tofq = args.fq

    # scan source
    scan_path = os.path.join(fpath, year)
    f = list_folders(scan_path, postfix=postfix)
    f = sorted(f, key=lambda x: x['path'])                                                                          
    

    if tofq:
        # copy to freundesquadrat
        if int(year) <= 2024:
            dpath = f"/home/koenig/MountPoints/fq/web/piwigo_prod/galleries/"
        else:
            dpath = f"/home/koenig/MountPoints/fq/web/piwigo_prod/galleries_{year}/"
        if os.path.exists(dpath) is False:
            print("Mountpoint does not exists:")
            print(dpath)
            print("Please mount the remote path")
            exit()
    copy_local(dpath, f, year, allow_copy=allow_copy, postfix=postfix)



if __name__ == "__main__":
    main()
