"""Проверка согласованности основного плана и процессных документов."""

import re
import unittest
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PLAN = ROOT / "docs" / "implementation-plan.md"
PROCESS = ROOT / "docs" / "plan-process.md"
TESTING = ROOT / "docs" / "plan-testing.md"
ARCHITECTURE = ROOT / "docs" / "ARCHITECTURE.md"
AGENTS = ROOT / "AGENTS.md"
README = ROOT / "README.md"
INSTALL = ROOT / "INSTALL.md"
EVIDENCE_README = ROOT / "docs" / "evidence" / "README.md"

STATUSES = {"план", "в работе", "выполнено"}
CONTOURS = ["Локально", "Docker", "Стенд", "Протокол", "—"]

CARD_RE = re.compile(
    r"^- \*\*(\d+\.\d{3}) · (план|в работе|выполнено) · (.+?) · (.+?)\.\*\* (.+)$"
)
LINK_RE = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
HEADING_RE = re.compile(r"^(#{1,6})\s+(.*)$")
CARD_NUM_RE = re.compile(r"\d+\.\d{3}")
TIMESTAMP = r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}"
START_RE = re.compile(rf"Взято в работу: (—|{TIMESTAMP})(?: \(оценочно\))?;")
FINISH_RE = re.compile(rf"Завершено: (—|{TIMESTAMP})(?: \(оценочно\))?;")
DURATION_RE = re.compile(r"Время работы: (\d+h(?:\d+m)?|\d+m)(?: \(оценочно\))?\.")


def duration_minutes(value):
    hours = re.search(r"(\d+)h", value)
    minutes = re.search(r"(\d+)m", value)
    return (int(hours.group(1)) * 60 if hours else 0) + (int(minutes.group(1)) if minutes else 0)


def slugify(text):
    text = text.strip().lower()
    text = re.sub(r"[^\w\s-]", "", text, flags=re.UNICODE)
    return re.sub(r"\s+", "-", text.strip())


def read_lines(path):
    return path.read_text(encoding="utf-8").splitlines()


def heading_anchors(path):
    anchors = set()
    seen = {}
    in_fence = False
    fence_marker = None
    for line in read_lines(path):
        stripped = line.lstrip()
        if stripped.startswith(("```", "~~~")):
            marker = stripped[:3]
            if not in_fence:
                in_fence = True
                fence_marker = marker
            elif marker == fence_marker:
                in_fence = False
                fence_marker = None
            continue
        if in_fence:
            continue
        match = HEADING_RE.match(line)
        if not match:
            continue
        slug = slugify(match.group(2))
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        anchors.add(slug if count == 0 else f"{slug}-{count}")
    return anchors


def parse_cards(path):
    cards = []
    optional = False
    in_fence = False
    fence_marker = None
    for lineno, line in enumerate(read_lines(path), 1):
        stripped = line.lstrip()
        if stripped.startswith(("```", "~~~")):
            marker = stripped[:3]
            if not in_fence:
                in_fence = True
                fence_marker = marker
            elif marker == fence_marker:
                in_fence = False
                fence_marker = None
            continue
        if in_fence:
            continue
        if line.startswith("## "):
            optional = "опциональная ветка" in line
            continue
        if not line.startswith("- **"):
            continue
        match = CARD_RE.match(line)
        if match is None:
            raise AssertionError(
                f"{path.name}:{lineno}: строка карточки не разбирается: {line[:80]}"
            )
        number, status, contour, title, body = match.groups()
        cards.append({
            "number": number,
            "status": status,
            "contour": contour,
            "title": title,
            "body": body,
            "optional": optional,
            "lineno": lineno,
        })
    return cards


def link_targets(path):
    targets = []
    for raw in LINK_RE.findall(path.read_text(encoding="utf-8")):
        target = raw.strip()
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        targets.append(target)
    return targets


class TestPlanCards(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cards = parse_cards(PLAN)

    def test_cards_exist(self):
        self.assertTrue(self.cards, "план не содержит карточек")

    def test_numbers_unique(self):
        numbers = [card["number"] for card in self.cards]
        self.assertEqual(len(numbers), len(set(numbers)), "номера карточек не уникальны")

    def test_status_dictionary(self):
        for card in self.cards:
            self.assertIn(card["status"], STATUSES, card["number"])

    def test_contour_dictionary(self):
        for card in self.cards:
            parts = card["contour"].split(", ")
            self.assertTrue(parts, card["number"])
            self.assertEqual(len(parts), len(set(parts)), card["number"])
            indexes = []
            for part in parts:
                self.assertIn(part, CONTOURS, f"{card['number']}: контур {part!r}")
                indexes.append(CONTOURS.index(part))
            self.assertEqual(indexes, sorted(indexes), f"{card['number']}: порядок контуров")

    def test_single_active_card(self):
        active = [card for card in self.cards if card["status"] == "в работе"]
        self.assertLessEqual(len(active), 1, "больше одной карточки «в работе»")
        linear = [card for card in self.cards if not card["optional"]]
        unclosed = [card for card in linear if card["status"] != "выполнено"]
        if active:
            self.assertTrue(unclosed, "все карточки закрыты, но есть «в работе»")
            self.assertEqual(
                active[0]["number"],
                unclosed[0]["number"],
                "«в работе» должна быть первой незакрытой карточкой линейного потока",
            )

    def test_blocker_fields(self):
        numbers = {card["number"] for card in self.cards}
        for card in self.cards:
            body = card["body"]
            self.assertIn("Внутренние блокеры:", body, card["number"])
            self.assertIn("Внешние блокеры:", body, card["number"])
            internal = body.split("Внутренние блокеры:", 1)[1]
            internal = internal.split("Внешние блокеры:", 1)[0]
            for ref in CARD_NUM_RE.findall(internal):
                self.assertIn(ref, numbers, f"{card['number']}: внутренний блокер {ref}")
                self.assertNotEqual(ref, card["number"], f"{card['number']}: ссылка на себя")
    def test_timing_fields(self):
        for card in self.cards:
            body = card["body"]
            starts = START_RE.findall(body)
            finishes = FINISH_RE.findall(body)
            durations = DURATION_RE.findall(body)
            self.assertEqual(len(starts), 1, f"{card['number']}: одно поле старта")
            self.assertEqual(len(finishes), 1, f"{card['number']}: одно поле завершения")
            self.assertEqual(len(durations), 1, f"{card['number']}: одна Jira-длительность")
            started, finished = starts[0], finishes[0]
            minutes = duration_minutes(durations[0])
            status = card["status"]
            if status == "выполнено":
                self.assertNotEqual(started, "—", card["number"])
                self.assertNotEqual(finished, "—", card["number"])
                self.assertGreater(minutes, 0, card["number"])
                self.assertGreaterEqual(
                    datetime.fromisoformat(finished), datetime.fromisoformat(started), card["number"]
                )
            elif status == "в работе":
                self.assertNotEqual(started, "—", card["number"])
                self.assertEqual(finished, "—", card["number"])
            elif started == "—":
                self.assertEqual(finished, "—", card["number"])
                self.assertEqual(minutes, 0, card["number"])
            else:
                self.assertEqual(finished, "—", card["number"])

    def test_jira_duration(self):
        for value, expected in (("0m", 0), ("45m", 45), ("2h", 120), ("1h30m", 90)):
            self.assertEqual(duration_minutes(value), expected)


class TestProcessLinks(unittest.TestCase):
    def test_plan_and_agents_reference_process_docs(self):
        for path in (PLAN, AGENTS):
            with self.subTest(path=path.name):
                resolved = {
                    (path.parent / target.split("#", 1)[0]).resolve()
                    for target in link_targets(path)
                }
                self.assertIn(PROCESS.resolve(), resolved, f"{path.name} → plan-process.md")
                self.assertIn(TESTING.resolve(), resolved, f"{path.name} → plan-testing.md")

    def test_main_documents_reference_architecture(self):
        for path in (PLAN, AGENTS, README, INSTALL):
            with self.subTest(path=path.name):
                resolved = {
                    (path.parent / target.split("#", 1)[0]).resolve()
                    for target in link_targets(path)
                }
                self.assertIn(ARCHITECTURE.resolve(), resolved, f"{path.name} → ARCHITECTURE.md")

    def test_relative_links_resolve(self):
        for path in (PLAN, PROCESS, TESTING, ARCHITECTURE, AGENTS, README, INSTALL, EVIDENCE_README):
            for target in link_targets(path):
                file_part, _, anchor = target.partition("#")
                if not file_part:
                    continue
                resolved = (path.parent / file_part).resolve()
                self.assertTrue(
                    resolved.exists(), f"{path.name}: ссылка не разрешается: {target}"
                )
                if anchor and resolved.is_file() and resolved.suffix == ".md":
                    self.assertIn(
                        anchor,
                        heading_anchors(resolved),
                        f"{path.name}: якорь не найден: {target}",
                    )


if __name__ == "__main__":
    unittest.main()
