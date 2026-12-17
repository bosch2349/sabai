"""결과 파일(마크다운)을 맥 내장 모델이 읽을 만큼 줄인다: 제목·개수 줄은 모두, 항목은 섹션마다 앞쪽 몇 개만."""
import re, sys

PER_SECTION = 3
ITEM_CHARS = 55   # ponytail: on-device context ~4k tokens; long subjects get cut


def row(line):
    if line.startswith("|"):
        cells = [c.strip() for c in line.strip("|").split("|")]
        return " · ".join(c for c in cells if c and c != "-")
    return line[2:]


def brief(text, per_section=PER_SECTION):
    out, items, header = [], [], None

    def flush():
        if header and items:
            out.append(header)
            # a cut URL is a wrong URL: the model gets "(링크 있음)" and asks cancel_links for the full one
            out.extend("- " + re.sub(r"https?://\S+", "(링크 있음)", i, flags=re.I)[:ITEM_CHARS] for i in items[:per_section])
            if len(items) > per_section:
                out.append(f"- … 외 {len(items) - per_section}건")

    lines = text.splitlines()
    for n, line in enumerate(lines):
        is_table_head = n + 1 < len(lines) and lines[n + 1].startswith("|---")
        if line.startswith("## "):
            flush()
            header, items = line, []
        elif line.startswith("# ") or line.startswith("생성:"):
            out.append(line)
        elif line.startswith("- ") or (line.startswith("|") and not line.startswith("|---") and not is_table_head):
            items.append(row(line))
    flush()
    return "\n".join(out)


if __name__ == "__main__":
    print(brief(open(sys.argv[1], encoding="utf-8").read()))
