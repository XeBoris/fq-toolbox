import argparse
import re
import shutil
from datetime import datetime
from pathlib import Path


SUPPORTED_EXTENSIONS = {".jpg", ".jpeg", ".png"}
SHORT_TS_RE = re.compile(r"^(?:IMG_)?(\d{6})_(\d{6})(?:_|$)", re.IGNORECASE)
LONG_TS_RE = re.compile(r"^(?:IMG_)?(\d{8})_(\d{6})\d*(?:_|$)", re.IGNORECASE)
BURST_RE = re.compile(r"_?BURST(?:100|[1-9]?\d|0\d)", re.IGNORECASE)


def normalize_extension(file_path: Path) -> str:
    """Normalize supported image extensions to .jpg or .png."""
    if file_path.suffix.lower() in {".jpg", ".jpeg"}:
        return ".jpg"
    return ".png"


def remove_burst(text: str) -> str:
    """Remove BURST0..BURST100 tokens from a string."""
    return BURST_RE.sub("", text)


def get_prefix_from_filename(file_path: Path, required_format: str = "%Y%m%d_%H%M%S") -> str:
    """Extract timestamp from filename or fallback to file mtime, formatted per required_format."""
    stem = file_path.stem

    # Match YYYYMMDD_HHMMSS[subseconds] (e.g. IMG_20261020_123046043_BURST1)
    long_match = LONG_TS_RE.match(stem)
    if long_match:
        date_part, time_part = long_match.group(1), long_match.group(2)
        try:
            ts = datetime.strptime(f"{date_part}_{time_part}", "%Y%m%d_%H%M%S")
            return ts.strftime(required_format)
        except ValueError:
            pass

    # Match YYMMDD_HHMMSS (e.g. 260121_133459_HEIC)
    short_match = SHORT_TS_RE.match(stem)
    if short_match:
        date_part, time_part = short_match.group(1), short_match.group(2)
        try:
            ts = datetime.strptime(f"{date_part}_{time_part}", "%y%m%d_%H%M%S")
            return ts.strftime(required_format)
        except ValueError:
            pass

    # Fallback to file modification time
    ts = datetime.fromtimestamp(file_path.stat().st_mtime)
    return ts.strftime(required_format)


def build_unique_target_path(
    dest_dir: Path,
    base_prefix: str,
    suffix: str | None = None,
    ext: str | None = None,
) -> Path:
    """Ensure target filename does not collide with an existing file in dest_dir."""
    if ext is None:
        raise ValueError("You need an extension: .jpg or .png")

    clean_suffix = "suffix" if suffix is None else remove_burst(suffix)
    clean_suffix = clean_suffix.lstrip("_")
    if clean_suffix.endswith(ext):
        clean_suffix = clean_suffix[: -len(ext)]

    formatted_suffix = f"_{clean_suffix}{ext}" if clean_suffix else ext

    candidate = dest_dir / f"{base_prefix}_0{formatted_suffix}"
    if not candidate.exists():
        return candidate

    counter = 1
    while True:
        candidate = dest_dir / f"{base_prefix}_{counter}{formatted_suffix}"
        if not candidate.exists():
            return candidate
        counter += 1


def process_folder(
    src_dir: Path,
    dest_dir: Path,
    move_files: bool = False,
    suffix: str | None = None,
    required_format: str = "%Y%m%d_%H%M%S",
) -> None:
    """Copy or move supported images with normalized timestamp-based names."""
    if not src_dir.is_dir():
        raise NotADirectoryError(f"Source folder does not exist: {src_dir}")

    dest_dir.mkdir(parents=True, exist_ok=True)

    image_files = sorted(
        p for p in src_dir.iterdir()
        if p.is_file() and p.suffix.lower() in SUPPORTED_EXTENSIONS
    )

    if not image_files:
        print(f"No JPG or PNG files found in '{src_dir}'.")
        return

    for file_path in image_files:
        prefix = get_prefix_from_filename(file_path, required_format=required_format)
        ext = normalize_extension(file_path)
        target_path = build_unique_target_path(dest_dir, prefix, suffix=suffix, ext=ext)

        if move_files:
            shutil.move(str(file_path), str(target_path))
            action = "Moved"
        else:
            shutil.copy2(str(file_path), str(target_path))
            action = "Copied as"

        print(f"{action}: {file_path.name} -> {target_path.name}")


def main() -> None:
    """Parse CLI arguments and run rename/copy processing."""
    parser = argparse.ArgumentParser(
        description="Rename JPG and PNG files to <prefix>_<counter>_<suffix>.<ext> into another folder."
    )
    parser.add_argument("source_folder", type=Path, help="Folder containing existing JPG/PNG files")
    parser.add_argument("target_folder", type=Path, help="Destination folder for renamed JPG/PNG files")
    parser.add_argument("suffix", type=str, nargs="?", default="x_koenig", help="Filename suffix")
    parser.add_argument(
        "--format",
        dest="required_format",
        default="%Y%m%d_%H%M%S",
        help="Output timestamp strftime format (default: %%Y%%m%%d_%%H%%M%%S)",
    )
    parser.add_argument(
        "--move",
        action="store_true",
        help="Move (delete from source) instead of copying files to the target folder",
    )

    args = parser.parse_args()
    process_folder(
        args.source_folder,
        args.target_folder,
        move_files=args.move,
        suffix=args.suffix,
        required_format=args.required_format,
    )


if __name__ == "__main__":
    main()
