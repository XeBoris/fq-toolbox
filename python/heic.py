import argparse
from datetime import datetime
from pathlib import Path
from PIL import Image, ImageOps
from pillow_heif import register_heif_opener

register_heif_opener()

# EXIF tag IDs:
# 36867 = DateTimeOriginal
# 36868 = DateTimeDigitized
# 306   = DateTime
EXIF_DATE_TAGS = (36867, 36868, 306)


def get_timestamp_prefix(img: Image.Image, file_path: Path) -> str:
    """Return YYMMDD_HHMMSS from EXIF date tags or fall back to file mtime."""
    exif = img.getexif()
    for tag_id in EXIF_DATE_TAGS:
        raw_dt = exif.get(tag_id)
        if raw_dt and isinstance(raw_dt, str):
            raw_dt = raw_dt.strip()
            for fmt in ("%Y:%m:%d %H:%M:%S", "%Y-%m-%d %H:%M:%S"):
                try:
                    dt = datetime.strptime(raw_dt, fmt)
                    return dt.strftime("%y%m%d_%H%M%S")
                except ValueError:
                    continue

    fallback_dt = datetime.fromtimestamp(file_path.stat().st_mtime)
    return fallback_dt.strftime("%y%m%d_%H%M%S")


def convert_heic_to_png(input_dir: Path, output_dir: Path, pattern: str = "*.HEIC") -> None:
    """Convert matching HEIC files to PNG with timestamp-based output names."""
    if not input_dir.is_dir():
        raise FileNotFoundError(f"Input directory does not exist: {input_dir}")

    output_dir.mkdir(parents=True, exist_ok=True)

    heic_files = sorted(p for p in input_dir.glob(pattern) if p.is_file())
    if not heic_files:
        print(f"No files matching '{pattern}' found in '{input_dir}'.")
        return

    converted_count = 0
    for heic_path in heic_files:
        ext_label = heic_path.suffix.lstrip(".") or "HEIC"
        try:
            with Image.open(heic_path) as img:
                ts = get_timestamp_prefix(img, heic_path)
                out_name = f"{ts}_{ext_label}.png"
                png_path = output_dir / out_name

                # Avoid overwriting if two photos share the exact same second
                counter = 1
                while png_path.exists():
                    png_path = output_dir / f"{ts}_{counter}_{ext_label}.png"
                    counter += 1

                oriented_img = ImageOps.exif_transpose(img)
                oriented_img.save(png_path, format="PNG")
                converted_count += 1
                print(f"Converted: {heic_path.name} -> {png_path.name}")
        except Exception as exc:
            print(f"Failed to convert '{heic_path.name}': {exc}")

    print(f"Done. Converted {converted_count} of {len(heic_files)} file(s) to '{output_dir}'.")


def main() -> None:
    """Parse CLI arguments and run HEIC to PNG conversion."""
    parser = argparse.ArgumentParser(
        description="Convert HEIC files to PNG named YYMMDD_HHMMSS_<ext>.png using EXIF capture date."
    )
    parser.add_argument("input_folder", type=Path, help="Source folder containing HEIC files")
    parser.add_argument("output_folder", type=Path, help="Destination folder for PNG files")
    parser.add_argument(
        "--pattern",
        default="*.HEIC",
        help="Glob pattern to match files (default: *.HEIC)",
    )
    args = parser.parse_args()

    convert_heic_to_png(args.input_folder, args.output_folder, args.pattern)


if __name__ == "__main__":
    main()
