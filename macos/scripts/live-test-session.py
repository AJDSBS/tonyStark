#!/usr/bin/env python3
"""Session store and report writer for live-test.sh, with the standard library only.

live-test.sh asks the questions; this file keeps what was answered. A session is one JSON file,
session-<id>.json in the report directory, rewritten atomically (a temporary file, fsync, rename) after every
answer, with the previous version kept beside it as .bak so a damaged file can be recovered.

  live-test-session.py new --dir D --now N ...          create a session, print its path
  live-test-session.py find --dir D [--spec S] ...      print the newest unfinished session (or the one named)
  live-test-session.py get FILE KEY                      print one stored value
  live-test-session.py plan FILE --steps S               the selected sections and their state, tab separated
  live-test-session.py status FILE --steps S             what is done and what is left, in minutes
  live-test-session.py prepare FILE --steps S --now N    set aside sections that were interrupted or whose steps changed
  live-test-session.py answer|section-open|section-done|calibration|sitting-start|sitting-end|...   see main()
  live-test-session.py report FILE --steps S --out R     the one merged report, plus the block to paste back

Times are seconds since the epoch, passed in by the caller so tests can move the clock.
"""
import argparse
import calendar
import hashlib
import json
import os
import re
import shutil
import statistics
import sys
import time

FORMAT = 1
COUNTED = ("step", "auto")


class SessionError(Exception):
    pass


def warn(text):
    sys.stderr.write("warning: %s\n" % text)


def iso(ts):
    return time.strftime("%Y-%m-%d %H:%M:%S %z", time.localtime(ts))


def plural(n, word):
    return "%d %s%s" % (n, word, "" if n == 1 else "s")


def normal_requirement(text):
    return re.sub(r'["\s]', "", text or "").lower()


def load_steps(path):
    sections = []
    current = None
    with open(path, encoding="utf-8") as handle:
        lines = handle.read().splitlines()
    for raw in lines:
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        fields = raw.split("|")
        if fields[0] == "S":
            current = {"id": fields[1], "minutes": int(fields[2]), "tier": fields[3], "title": fields[4],
                       "depends": fields[5] if len(fields) > 5 else "-", "steps": []}
            sections.append(current)
        elif current is not None:
            current["steps"].append({"kind": fields[0], "id": fields[1]})
    for section in sections:
        joined = ",".join("%s:%s" % (step["kind"], step["id"]) for step in section["steps"])
        section["sig"] = hashlib.sha1(joined.encode("utf-8")).hexdigest()[:12]
    return sections


def wanted(sections, selection):
    only = [item for item in selection.get("only", "").split(",") if item]
    chosen = []
    for section in sections:
        if selection.get("core") and section["tier"] != "core":
            continue
        if only and section["id"] not in only:
            continue
        chosen.append(section)
    return chosen


def validate(data):
    if not isinstance(data, dict):
        raise SessionError("it is not a JSON object")
    if data.get("format") != FORMAT:
        raise SessionError("unknown format %r" % (data.get("format"),))
    if not isinstance(data.get("id"), str) or not data["id"]:
        raise SessionError("it has no session id")
    for key, kind in (("answers", list), ("superseded", list), ("sittings", list), ("calibration", list),
                      ("sections", dict), ("selection", dict)):
        if not isinstance(data.get(key), kind):
            raise SessionError("%s is missing or has the wrong type" % key)
    for answer in data["answers"]:
        if not isinstance(answer, dict) or not isinstance(answer.get("step"), str) or not isinstance(answer.get("result"), str):
            raise SessionError("an answer is malformed")
    for sitting in data["sittings"]:
        if not isinstance(sitting, dict) or not isinstance(sitting.get("started"), (int, float)):
            raise SessionError("a sitting is malformed")
    for name, section in data["sections"].items():
        if not isinstance(section, dict) or section.get("state") not in ("open", "done"):
            raise SessionError("section %s is malformed" % name)


def save(path, data, backup=True):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8") as handle:
            handle.write(json.dumps(data, indent=1, sort_keys=True, ensure_ascii=False))
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        if backup and os.path.exists(path):
            shutil.copyfile(path, tmp + ".bak")
            os.replace(tmp + ".bak", path + ".bak")
        os.replace(tmp, path)
    finally:
        for leftover in (tmp, tmp + ".bak"):
            if os.path.exists(leftover):
                os.remove(leftover)


def read_one(path):
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        validate(data)
    except (OSError, ValueError, SessionError) as error:
        raise SessionError("%s: %s" % (os.path.basename(path), error))
    return data


def load(path):
    try:
        return read_one(path)
    except SessionError as first:
        if not os.path.exists(path):
            raise SessionError("%s does not exist" % path)
        try:
            data = read_one(path + ".bak")
        except SessionError as second:
            raise SessionError("%s; its backup is no good either (%s)" % (first, second))
        warn("%s; recovered from its backup, so the last answer may need repeating" % first)
        save(path, data, backup=False)
        return data


def session_files(directory):
    try:
        names = sorted(name for name in os.listdir(directory) if re.match(r"^session-.+\.json$", name))
    except OSError:
        return []
    return [os.path.join(directory, name) for name in names]


def resolve_spec(directory, spec):
    for candidate in (spec, os.path.join(directory, spec), os.path.join(directory, "session-%s.json" % spec)):
        if os.path.isfile(candidate):
            return candidate
    matches = [path for path in session_files(directory) if os.path.basename(path)[len("session-"):].startswith(spec)]
    if len(matches) == 1:
        return matches[0]
    if matches:
        raise SessionError("%s matches %d sessions; give more of the id" % (spec, len(matches)))
    raise SessionError("no session matching %s in %s" % (spec, directory))


def cmd_find(a):
    if a.spec:
        try:
            path = resolve_spec(a.dir, a.spec)
            load(path)
        except SessionError as error:
            sys.stderr.write("error: %s\n" % error)
            return 2
        print(path)
        return 0
    found, unreadable = [], 0
    for path in session_files(a.dir):
        try:
            data = load(path)
        except SessionError as error:
            warn("ignoring an unreadable session: %s" % error)
            unreadable += 1
            continue
        if a.dry >= 0 and bool(data.get("dry")) != bool(a.dry):
            continue
        found.append((bool(data.get("finished")), data.get("updated", 0), os.stat(path).st_mtime_ns, path))
    unfinished = [item for item in found if not item[0]]
    chosen = unfinished or (found if a.any else [])
    if not chosen:
        return 3 if unreadable else 1
    chosen.sort(key=lambda item: item[1:3])
    print(chosen[-1][3])
    return 0


def cmd_new(a):
    base = time.strftime("%Y%m%d-%H%M%S", time.localtime(a.now))
    sid, count = base, 1
    while os.path.exists(os.path.join(a.dir, "session-%s.json" % sid)):
        count += 1
        sid = "%s-%d" % (base, count)
    path = os.path.join(a.dir, "session-%s.json" % sid)
    data = {"format": FORMAT, "id": sid, "created": a.now, "updated": a.now, "dry": bool(a.dry), "app": a.app,
            "selection": {"core": bool(a.core), "only": a.only}, "sittings": [], "sections": {}, "answers": [],
            "superseded": [], "calibration": [], "cal_ok_at": a.now, "finished": None}
    save(path, data, backup=False)
    print(path)
    return 0


def mutate(a, change):
    data = load(a.session)
    change(data)
    data["updated"] = a.now
    save(a.session, data)
    return 0


def identity_of(answers):
    for answer in sorted(answers, key=lambda item: item.get("seq", 0), reverse=True):
        if answer.get("app_version") or answer.get("app_build") or answer.get("requirement"):
            return (answer.get("app_version", ""), answer.get("app_build", ""), answer.get("requirement", ""))
    return None


def identity_differs(old, new):
    pairs = ((old[0], new[0]), (old[1], new[1]), (normal_requirement(old[2]), normal_requirement(new[2])))
    return any(before and after and before != after for before, after in pairs)


def cmd_get(a):
    data = load(a.session)
    key = a.key
    value = ""
    if key == "selection_core":
        value = "1" if data["selection"].get("core") else "0"
    elif key == "selection_only":
        value = data["selection"].get("only", "")
    elif key in ("app", "id"):
        value = data.get(key, "")
    elif key == "dry":
        value = "1" if data.get("dry") else "0"
    elif key == "finished":
        value = "" if not data.get("finished") else str(int(data["finished"]))
    elif key == "sittings":
        value = str(len(data["sittings"]))
    elif key == "cal_ok_at":
        value = str(int(data.get("cal_ok_at", 0)))
    elif key == "last_display":
        value = data["sittings"][-1].get("display", "") if data["sittings"] else ""
    elif key == "preflight_ts":
        times = [item["ts"] for item in data["answers"] if item.get("section") == "pre" and item.get("kind") == "auto"]
        value = str(int(max(times))) if times else ""
    elif key == "pre_done":
        section = data["sections"].get("pre")
        value = "1" if section and section["state"] == "done" else "0"
    else:
        sys.stderr.write("error: unknown key %s\n" % key)
        return 2
    print(value)
    return 0


def section_state(data, section):
    stored = data["sections"].get(section["id"])
    if not stored:
        return "pending"
    if stored["state"] == "open":
        return "open"
    return "done" if stored.get("sig") == section["sig"] else "changed"


def cmd_plan(a):
    data = load(a.session)
    for section in wanted(load_steps(a.steps), data["selection"]):
        print("\t".join([section["id"], str(section["minutes"]), section_state(data, section), section["title"],
                         section["depends"], section["tier"]]))
    return 0


def left_of(data, sections):
    pending = [s for s in wanted(sections, data["selection"]) if section_state(data, s) != "done"]
    return pending, sum(s["minutes"] for s in pending)


def cmd_left(a):
    data = load(a.session)
    pending, minutes = left_of(data, load_steps(a.steps))
    print("%d\t%s" % (minutes, ",".join(s["id"] for s in pending)))
    return 0


def set_aside(data, sid, reason, now):
    kept = []
    for answer in data["answers"]:
        if answer.get("section") == sid:
            data["superseded"].append(dict(answer, reason=reason, set_aside_at=now))
        else:
            kept.append(answer)
    data["answers"] = kept
    data["sections"].pop(sid, None)
    data["finished"] = None


def cmd_prepare(a):
    sections = load_steps(a.steps)

    def change(data):
        for section in sections:
            state = section_state(data, section)
            if state not in ("open", "changed"):
                continue
            mine = [item for item in data["answers"] if item.get("section") == section["id"]]
            last = max(mine, key=lambda item: item.get("seq", 0))["step"] if mine else ""
            print("%s\t%s\t%d\t%s" % ("INTERRUPTED" if state == "open" else "CHANGED", section["id"], len(mine), last))
            set_aside(data, section["id"], "the section was interrupted and starts again from its first step" if state == "open"
                      else "the steps of this section changed since it was done", a.now)

    return mutate(a, change)


def cmd_reset(a):
    def change(data):
        for sid in [item for item in a.sections.split(",") if item]:
            set_aside(data, sid, a.reason, a.now)

    return mutate(a, change)


def cmd_set_selection(a):
    def change(data):
        data["selection"] = {"core": bool(a.core), "only": a.only}
        data["finished"] = None

    return mutate(a, change)


def cmd_affected(a):
    data = load(a.session)
    current = (a.version, a.build, a.requirement)
    for section in load_steps(a.steps):
        stored = data["sections"].get(section["id"])
        if not stored or stored["state"] != "done" or stored.get("stale") or section["id"] == "update":
            continue
        identity = identity_of([item for item in data["answers"] if item.get("section") == section["id"]])
        if identity and identity_differs(identity, current):
            print("\t".join([section["id"]] + list(identity)))
    return 0


def cmd_mark_stale(a):
    def change(data):
        for sid in [item for item in a.sections.split(",") if item]:
            identity = identity_of([item for item in data["answers"] if item.get("section") == sid]) or ("", "", "")
            data["sections"][sid]["stale"] = {"version": identity[0], "build": identity[1], "requirement": identity[2]}

    return mutate(a, change)


def cmd_sitting_start(a):
    def change(data):
        data["sittings"].append({"n": len(data["sittings"]) + 1, "started": a.now, "ended": None, "outcome": None,
                                 "resumed": bool(a.resumed), "system": a.system, "display": a.display,
                                 "app": {"version": a.version, "build": a.build, "requirement": a.requirement}})
        if a.app:
            data["app"] = a.app
        if not a.resumed:
            data["cal_ok_at"] = a.now

    return mutate(a, change)


def cmd_sitting_end(a):
    def change(data):
        if data["sittings"] and data["sittings"][-1].get("ended") is None:
            data["sittings"][-1]["ended"] = a.now
            data["sittings"][-1]["outcome"] = a.outcome

    return mutate(a, change)


def cmd_section_open(a):
    def change(data):
        stored = data["sections"].get(a.section)
        if stored:
            stored["state"] = "open"
            stored.pop("ended", None)
            return
        data["sections"][a.section] = {"state": "open", "started": a.now, "sitting": len(data["sittings"])}

    return mutate(a, change)


def cmd_section_done(a):
    sections = {s["id"]: s for s in load_steps(a.steps)}

    def change(data):
        stored = data["sections"].setdefault(a.section, {"state": "open", "started": a.now, "sitting": len(data["sittings"])})
        stored["state"] = "done"
        stored["ended"] = a.now
        stored["sig"] = sections[a.section]["sig"] if a.section in sections else ""

    return mutate(a, change)


def cmd_answer(a):
    def change(data):
        sitting = data["sittings"][-1] if data["sittings"] else {}
        seq = max([item.get("seq", 0) for item in data["answers"] + data["superseded"]] + [0]) + 1
        rerun = False
        for old in [item for item in data["answers"] if item["step"] == a.step]:
            data["answers"].remove(old)
            data["superseded"].append(dict(old, reason=a.reason or "answered again", set_aside_at=a.now))
            rerun = rerun or bool(a.rerun)
        data["answers"].append({"seq": seq, "step": a.step, "section": a.section, "label": a.label, "kind": a.kind,
                                "result": a.result, "note": a.note, "ts": a.now, "sitting": len(data["sittings"]),
                                "app_version": a.version, "app_build": a.build, "requirement": a.requirement,
                                "macos": sitting.get("system", "").split("\n")[0], "display": sitting.get("display", ""),
                                "detail": a.detail, "detail_title": a.detail_title, "rerun": rerun})

    return mutate(a, change)


def cmd_calibration(a):
    def change(data):
        data["calibration"].append({"ts": a.now, "sitting": len(data["sittings"]), "section": a.section, "result": a.result})
        if a.result in ("pass", "recalibrated"):
            data["cal_ok_at"] = a.now

    return mutate(a, change)


def cmd_cal_fresh(a):
    return mutate(a, lambda data: data.__setitem__("cal_ok_at", a.now))


def cmd_last_answer(a):
    data = load(a.session)
    for answer in data["answers"]:
        if answer["step"] == a.step:
            print("%s\t%s" % (answer["result"], answer.get("note", "")))
    return 0


def cmd_finish(a):
    return mutate(a, lambda data: data.__setitem__("finished", a.now))


def counted_answers(data, sections):
    in_scope = {section["id"] for section in wanted(sections, data["selection"])}
    latest_sitting = len(data["sittings"])
    in_scope.update(sid for sid, section in data["sections"].items() if section.get("sitting") == latest_sitting)
    return [answer for answer in data["answers"] if answer.get("section") in in_scope and answer.get("kind") in COUNTED]


def counts(data, answers):
    passed = failed = skipped = old = 0
    for answer in answers:
        if data["sections"].get(answer.get("section"), {}).get("stale"):
            old += 1
        if answer["result"] == "p":
            passed += 1
        elif answer["result"] == "f":
            failed += 1
        else:
            skipped += 1
    return passed, failed, skipped, old


def cmd_counts(a):
    data = load(a.session)
    print("%d %d %d %d" % counts(data, counted_answers(data, load_steps(a.steps))))
    return 0


def cmd_status(a):
    data = load(a.session)
    sections = load_steps(a.steps)
    chosen = wanted(sections, data["selection"])
    only = data["selection"].get("only", "")
    scope = "--core" if data["selection"].get("core") else "every section"
    if only:
        scope = "sections " + only + (" (core only)" if data["selection"].get("core") else "")
    print("Session %s: %s, %s, %s." % (data["id"], "finished" if data.get("finished") else "not finished",
                                       plural(len(data["sittings"]), "sitting"), scope))
    done, left = [], []
    for section in chosen:
        state = section_state(data, section)
        mine = [item for item in data["answers"] if item.get("section") == section["id"]]
        if state == "done":
            tally = {r: sum(1 for item in mine if item["result"] == r and item.get("kind") in COUNTED) for r in "pfs"}
            stored = data["sections"][section["id"]]
            done.append("  %-10s %2d min  %d passed, %d failed, %d skipped (sitting %d)%s  %s"
                        % (section["id"], section["minutes"], tally["p"], tally["f"], tally["s"], stored.get("sitting", 0),
                           "  [older build]" if stored.get("stale") else "", section["title"]))
            continue
        extra = ""
        if state == "open":
            extra = "  [interrupted after %s: starts again from its first step]" % plural(len(mine), "answer")
        elif state == "changed":
            extra = "  [its steps changed since it was done: starts again]"
        left.append("  %-10s %2d min  %s%s" % (section["id"], section["minutes"], section["title"], extra))
    print("Done (%d):" % len(done))
    print("\n".join(done) if done else "  nothing yet")
    print("Left (%d):" % len(left))
    print("\n".join(left) if left else "  nothing")
    pending, minutes = left_of(data, sections)
    if pending:
        print("About %s left." % plural(minutes, "minute"))
    else:
        print("Every selected section is answered. --report rebuilds the merged report.")
    return 0


def latency_lines(log, data):
    windows = [(item["started"], item.get("ended", item["started"])) for item in data["sections"].values()
               if item["state"] == "done" and not item.get("stale")]
    if not os.path.isfile(log):
        return ["No timing log at %s. Choose Debug → Log timing to file before the pointing section next time." % log]
    pattern = r"^(\S+) ([0-9.]+) fps · motion→action p50/p95 ([0-9.]+)/([0-9.]+) ms \(n=(\d+)\) · inference ([0-9.–]+)(?:/([0-9.]+))?"
    rows = []
    with open(log, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            m = re.match(pattern, line)
            if not m or int(m.group(5)) <= 0:
                continue
            try:
                stamp = calendar.timegm(time.strptime(m.group(1), "%Y-%m-%dT%H:%M:%SZ"))
            except ValueError:
                continue
            if any(start <= stamp <= end + 5 for start, end in windows):
                rows.append((float(m.group(2)), float(m.group(3)), float(m.group(4)), int(m.group(5))))
    if not rows:
        return ["The timing log has no windows with commands in them from this session's sections."]
    fps = [r[0] for r in rows]
    p50 = [r[1] for r in rows]
    p95 = [r[2] for r in rows]
    return ["Latency from %d five-second windows with commands in them (%d samples), only from this session's sections across %s:"
            % (len(rows), sum(r[3] for r in rows), plural(len(data["sittings"]), "sitting")),
            "  motion-to-action p50: median %.1f ms, worst window %.1f ms" % (statistics.median(p50), max(p50)),
            "  motion-to-action p95: median %.1f ms, worst window %.1f ms" % (statistics.median(p95), max(p95)),
            "  frame rate: median %.1f fps, lowest %.1f fps" % (statistics.median(fps), min(fps))]


def order_key(order, answer):
    name = answer["step"]
    while name:
        if name in order:
            return (order[name], answer.get("seq", 0))
        name = name.rpartition(".")[0]
    return (len(order), answer.get("seq", 0))


def describe(identity):
    return "%s (%s)" % (identity.get("version") or "?", identity.get("build") or "?")


def result_line(answer, stale):
    note = " — %s" % answer["note"] if answer.get("note") else ""
    text = "%s: %s%s" % (answer["step"], answer.get("label", ""), note)
    tags = ""
    if stale:
        tags += " [old build %s]" % describe(stale)
    if answer.get("rerun"):
        tags += " [re-run %s]" % iso(answer["ts"])
    if answer["kind"] == "info":
        return "- info %s%s" % (text, tags)
    if answer["kind"] == "gate" and answer["result"] == "p":
        return "- gate %s: continued%s" % (answer["step"], tags)
    return {"p": "- **PASS** ", "f": "- **FAIL** "}.get(answer["result"], "- SKIP ") + text + tags


def build_report(data, sections, log, path):
    answers = counted_answers(data, sections)
    passed, failed, skipped, old = counts(data, answers)
    pending, minutes = left_of(data, sections)
    order = {}
    for section in sections:
        for step in section["steps"]:
            order[step["id"]] = len(order)
    out = ["# Tony Stark live test", ""]
    first = data["sittings"][0]["started"] if data["sittings"] else data["created"]
    out.append("Started %s. Session %s, %s." % (iso(first), data["id"], plural(len(data["sittings"]), "sitting")))
    if pending:
        out += ["", "**Not finished:** %s still to do (about %s). This report covers what has been answered so far." % (
            ", ".join(s["id"] for s in pending), plural(minutes, "minute"))]
    out += ["", "Sittings:", ""]
    for sitting in data["sittings"]:
        ended = iso(sitting["ended"]) if sitting.get("ended") else "not closed cleanly"
        app = sitting.get("app", {})
        extra = "app %s build %s" % (app.get("version") or "?", app.get("build") or "?")
        if sitting.get("display"):
            extra += ", display: %s" % sitting["display"]
        out.append("- Sitting %d%s: %s to %s (%s). %s" % (sitting["n"], " (resumed)" if sitting.get("resumed") else "",
                                                          iso(sitting["started"]), ended, sitting.get("outcome") or "paused", extra))
    if data["sittings"] and data["sittings"][-1].get("system"):
        out += ["", "~~~", data["sittings"][-1]["system"].rstrip("\n"), "~~~"]
    known = {s["id"] for s in sections}
    seen = [s for s in sections if s["id"] in data["sections"] or any(item.get("section") == s["id"] for item in data["answers"])]
    for extra_id in sorted({item.get("section") for item in data["answers"]} - known - {None, ""}):
        seen.append({"id": extra_id, "title": extra_id, "depends": "-"})
    for section in seen:
        stored = data["sections"].get(section["id"], {})
        stale = stored.get("stale")
        out += ["", "## %s" % section["title"], ""]
        if stored.get("started"):
            out += ["_Sitting %s, %s to %s._" % (stored.get("sitting", "?"), iso(stored["started"]),
                                                 iso(stored["ended"]) if stored.get("ended") else "not finished"), ""]
        if section.get("depends", "-") != "-":
            out += ["_Depends on %s. Skip if it is not in the build under test._" % section["depends"], ""]
        if stale:
            out += ["> Older build: these results were recorded on app %s and have not been redone. The installed app has changed since."
                    % describe(stale), ""]
        mine = [item for item in data["answers"] if item.get("section") == section["id"]]
        for answer in sorted(mine, key=lambda item: order_key(order, item)):
            if answer["kind"] == "depends":
                if answer["result"] != "p":
                    out.append("SKIPPED: %s is not in this build." % section["depends"])
                continue
            out.append(result_line(answer, stale))
            if answer.get("detail"):
                out += ["", "<details><summary>%s</summary>" % (answer.get("detail_title") or "details"), "", "~~~",
                        answer["detail"], "~~~", "", "</details>", ""]
    if data["calibration"]:
        words = {"pass": "the target landed where I pointed",
                 "recalibrated": "recalibrated, then the target landed where I pointed",
                 "skipped": "skipped, so that section's results are not backed by a re-check"}
        out += ["", "## Calibration re-checks", ""]
        for item in data["calibration"]:
            out.append("- %s, sitting %s, before %s: %s" % (iso(item["ts"]), item["sitting"], item["section"],
                                                           words.get(item["result"], item["result"])))
    numbers = latency_lines(log, data) if log else ["dry run: no timing log read"]
    out += ["", "## Numbers", "", "~~~"] + numbers + ["~~~"]
    summary = "Tony Stark live test %s: %d passed, %d failed, %d skipped." % (data["id"], passed, failed, skipped)
    failures = []
    for answer in sorted([item for item in answers if item["result"] == "f"],
                         key=lambda item: item["ts"]):
        note = " — %s" % answer["note"] if answer.get("note") else ""
        failures.append("- %s: %s%s" % (answer["step"], answer.get("label", ""), note))
    out += ["", "## Result", "", summary]
    if old:
        out += ["", "%s from an older build, marked above. Redo them with --restart-section." % plural(old, "result")]
    if failures:
        out += ["", "Failures:"] + failures
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(out) + "\n")
    paste = [summary]
    if data["sittings"]:
        paste.append("%s, %s to %s." % (plural(len(data["sittings"]), "sitting"), iso(data["sittings"][0]["started"]),
                                         iso(data["sittings"][-1].get("ended") or data["sittings"][-1]["started"])))
        if data["sittings"][-1].get("system"):
            paste += data["sittings"][-1]["system"].rstrip("\n").split("\n")
    if old:
        paste.append("%s from an older build." % plural(old, "result"))
    if pending:
        paste.append("Not finished: %s left (about %s)." % (", ".join(s["id"] for s in pending), plural(minutes, "minute")))
    if failures:
        paste += ["Failures:"] + failures
    if log:
        paste += latency_lines(log, data)
    paste.append("Full report: %s" % path)
    return "\n".join(paste)


def cmd_report(a):
    print(build_report(load(a.session), load_steps(a.steps), a.timing_log, a.out))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    def add(name, function, session=True, steps=False, now=True):
        p = sub.add_parser(name)
        if session:
            p.add_argument("session")
        if steps:
            p.add_argument("--steps", required=True)
        if now:
            p.add_argument("--now", type=int, default=0)
        p.set_defaults(function=function)
        return p

    p = add("new", cmd_new, session=False)
    p.add_argument("--dir", required=True)
    p.add_argument("--app", default="")
    p.add_argument("--core", type=int, default=0)
    p.add_argument("--only", default="")
    p.add_argument("--dry", type=int, default=0)
    p = add("find", cmd_find, session=False, now=False)
    p.add_argument("--dir", required=True)
    p.add_argument("--spec", default="")
    p.add_argument("--dry", type=int, default=0, help="1 dry runs only, 0 real runs only, -1 either")
    p.add_argument("--any", action="store_true")
    p = add("get", cmd_get, now=False)
    p.add_argument("key")
    add("plan", cmd_plan, steps=True, now=False)
    add("left", cmd_left, steps=True, now=False)
    add("status", cmd_status, steps=True, now=False)
    add("prepare", cmd_prepare, steps=True)
    p = add("reset", cmd_reset)
    p.add_argument("--sections", required=True)
    p.add_argument("--reason", default="redone")
    p = add("set-selection", cmd_set_selection)
    p.add_argument("--core", type=int, default=0)
    p.add_argument("--only", default="")
    p = add("affected", cmd_affected, steps=True, now=False)
    for flag in ("version", "build", "requirement"):
        p.add_argument("--" + flag, default="")
    p = add("mark-stale", cmd_mark_stale)
    p.add_argument("--sections", required=True)
    p = add("sitting-start", cmd_sitting_start)
    p.add_argument("--resumed", type=int, default=0)
    for flag in ("app", "system", "display", "version", "build", "requirement"):
        p.add_argument("--" + flag, default="")
    p = add("sitting-end", cmd_sitting_end)
    p.add_argument("--outcome", default="paused")
    p = add("section-open", cmd_section_open)
    p.add_argument("--section", required=True)
    p = add("section-done", cmd_section_done, steps=True)
    p.add_argument("--section", required=True)
    p = add("answer", cmd_answer)
    for flag in ("step", "section", "label", "kind", "result"):
        p.add_argument("--" + flag, required=True)
    for flag in ("note", "detail", "detail-title", "reason", "version", "build", "requirement"):
        p.add_argument("--" + flag, default="")
    p.add_argument("--rerun", type=int, default=0)
    p = add("calibration", cmd_calibration)
    p.add_argument("--section", required=True)
    p.add_argument("--result", required=True)
    add("cal-fresh", cmd_cal_fresh)
    p = add("last-answer", cmd_last_answer, now=False)
    p.add_argument("step")
    add("finish", cmd_finish)
    add("counts", cmd_counts, steps=True, now=False)
    p = add("report", cmd_report, steps=True, now=False)
    p.add_argument("--out", required=True)
    p.add_argument("--timing-log", default="")
    args = parser.parse_args(argv)
    try:
        return args.function(args)
    except SessionError as error:
        sys.stderr.write("error: %s\n" % error)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
