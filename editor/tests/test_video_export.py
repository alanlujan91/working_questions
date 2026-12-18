"""Tests for client-side chart video export (MacroDeskVideo / mediabunny)."""
from __future__ import annotations

import functools
import hashlib
import http.server
import json
import os
import shutil
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from editor import assemble

PUBLIC = ROOT / "public"
SITE = PUBLIC / "site"

PLAYWRIGHT_E2E_SCRIPT = r"""
import json, sys
from pathlib import Path
from playwright.sync_api import sync_playwright

base_url = sys.argv[1]
out_dir = Path(sys.argv[2])
errors = []

def run():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        context = browser.new_context(accept_downloads=True, viewport={"width": 1280, "height": 900})
        page = context.new_page()
        page.on("pageerror", lambda err: errors.append(f"pageerror: {err}"))
        page.on("console", lambda msg: errors.append(f"console.{msg.type}: {msg.text}") if msg.type == "error" else None)

        # 1. Line chart test on releases/jobs/index.html
        page.goto(f"{base_url}/releases/jobs/index.html", wait_until="networkidle")
        vid_btns = page.locator('button.fig-act-btn[data-fig-action="video"]')
        line_count = vid_btns.count()
        assert line_count >= 1, f"Expected >= 1 Video buttons on jobs release, got {line_count}"

        vid_btns.first.click()
        dlg = page.locator("dialog.video-dialog[open]")
        dlg.wait_for(state="visible", timeout=5000)

        # Default horizontal 16:9 (1920x1080) and credit checked
        horiz = dlg.locator('input[name="vd-fmt"][value="horizontal"]')
        assert horiz.is_checked(), "Horizontal 16:9 should be checked by default"
        dims = dlg.evaluate('''d => {
            const c = d.querySelector('canvas.vd-canvas');
            return { w: c.width, h: c.height };
        }''')
        assert dims == {"w": 1920, "h": 1080}, f"Unexpected default dims: {dims}"

        credit_cb = dlg.locator("label.vd-check input[type='checkbox']").first
        assert credit_cb.is_checked(), "Mike Konczal credit should be checked by default"
        before_credit = dlg.evaluate("d => d.querySelector('canvas.vd-canvas').toDataURL()")
        credit_cb.uncheck()
        after_credit = dlg.evaluate("d => d.querySelector('canvas.vd-canvas').toDataURL()")
        assert before_credit != after_credit, "Unchecking credit did not update canvas"
        credit_cb.check()

        # Vertical 9:16 app-safe + safe-zone checkbox visibility
        v_room = dlg.locator('input[name="vd-fmt"][value="vertical-room"]')
        v_room.check()
        vdims = dlg.evaluate('''d => {
            const c = d.querySelector('canvas.vd-canvas');
            return { w: c.width, h: c.height };
        }''')
        assert vdims == {"w": 1080, "h": 1920}, f"Unexpected vertical dims: {vdims}"
        safe_cb = dlg.locator("label.vd-check").nth(1)
        assert not safe_cb.is_hidden(), "Safe-zone toggle should be visible for vertical-room"
        safe_cb.locator("input[type='checkbox']").check()
        safe_cb.locator("input[type='checkbox']").uncheck()

        # Timing inputs: defaults (4s draw + 2s hold = 6s total), custom values, clamping, and hold=0 settlement
        draw_in = dlg.locator('input[name="vd-draw"]')
        hold_in = dlg.locator('input[name="vd-hold"]')
        total_out = dlg.locator('.vd-timing-total')
        assert draw_in.input_value() == "4", f"Expected default draw=4, got {draw_in.input_value()}"
        assert hold_in.input_value() == "2", f"Expected default hold=2, got {hold_in.input_value()}"
        assert total_out.text_content() == "6s total", f"Expected '6s total', got {total_out.text_content()}"
        assert dlg.locator('input[type="range"]').get_attribute("max") == "6"

        draw_in.fill("3")
        draw_in.dispatch_event("change")
        hold_in.fill("5")
        hold_in.dispatch_event("change")
        assert total_out.text_content() == "8s total", f"Expected '8s total', got {total_out.text_content()}"
        assert dlg.locator('input[type="range"]').get_attribute("max") == "8"

        draw_in.fill("99")
        draw_in.dispatch_event("change")
        assert draw_in.input_value() == "12", f"Expected draw clamped to 12, got {draw_in.input_value()}"
        draw_in.fill("0")
        draw_in.dispatch_event("change")
        assert draw_in.input_value() == "1", f"Expected draw clamped to 1, got {draw_in.input_value()}"

        hold_in.fill("99")
        hold_in.dispatch_event("change")
        assert hold_in.input_value() == "12", f"Expected hold clamped to 12, got {hold_in.input_value()}"
        hold_in.fill("-5")
        hold_in.dispatch_event("change")
        assert hold_in.input_value() == "0", f"Expected hold clamped to 0, got {hold_in.input_value()}"

        draw_in.fill("2")
        draw_in.dispatch_event("change")
        hold_in.fill("0")
        hold_in.dispatch_event("change")
        assert total_out.text_content() == "2s total"
        assert dlg.locator('input[type="range"]').get_attribute("max") == "2"

        hold0_check = dlg.evaluate('''() => {
            const timing = window.MacroDeskVideo.resolveTiming({ drawDuration: 2, holdDuration: 0 });
            const fig = document.querySelector('button.fig-act-btn[data-fig-action="video"]').closest('figure');
            const dlBtn = fig.querySelector('button.dl');
            const spec = dlBtn._wqVideoSpec();
            const prep = window.MacroDeskVideo.prepareChart(spec);
            const opts = { title: spec.title || '', palette: window.MacroDeskVideo.paletteFor('#ffffff'), format: 'horizontal', drawDuration: 2, holdDuration: 0, credit: true, safeOverlay: false };
            const c1 = document.createElement('canvas'); c1.width = 1920; c1.height = 1080;
            const c2 = document.createElement('canvas'); c2.width = 1920; c2.height = 1080;
            window.MacroDeskVideo.drawFrame(c1.getContext('2d'), (2 * 30 - 1) / 30, opts, prep, spec);
            window.MacroDeskVideo.drawFrame(c2.getContext('2d'), 2.0, opts, prep, spec);
            return { timing, settledMatch: c1.toDataURL() === c2.toDataURL() };
        }''')
        assert hold0_check["timing"]["total"] == 2, f"Unexpected hold=0 timing: {hold0_check['timing']}"
        assert hold0_check["timing"]["staticAfter"] <= 2 - 1 / 30 + 1e-6, f"staticAfter too late: {hold0_check['timing']}"
        assert hold0_check["settledMatch"], "Final frame at t=(2*30-1)/30 did not match settled frame at t=2.0"

        draw_in.fill("4")
        draw_in.dispatch_event("change")
        hold_in.fill("2")
        hold_in.dispatch_event("change")
        assert total_out.text_content() == "6s total"

        # Back to horizontal + custom color picker
        horiz.check()
        before_color = dlg.evaluate("d => d.querySelector('canvas.vd-canvas').toDataURL()")
        dlg.locator('input[type="color"]').fill("#102a43")
        dlg.locator('input[type="color"]').dispatch_event("input")
        after_color = dlg.evaluate("d => d.querySelector('canvas.vd-canvas').toDataURL()")
        assert before_color != after_color, "Custom color picker did not update canvas"
        checked_swatches = dlg.locator('input[name="vd-bg"]:checked').count()
        assert checked_swatches == 0, f"Expected preset swatches unchecked after custom color, got {checked_swatches}"

        # Export MP4 for line chart
        with page.expect_download(timeout=45000) as dl_info:
            dlg.locator("button.vd-primary").click()
        dl = dl_info.value
        assert dl.suggested_filename.endswith(".mp4"), f"Expected .mp4 download, got {dl.suggested_filename}"
        line_mp4 = out_dir / "line.mp4"
        dl.save_as(str(line_mp4))
        line_bytes = line_mp4.read_bytes()
        assert len(line_bytes) > 4096, f"Line MP4 too small: {len(line_bytes)}"
        assert line_bytes[4:8] == b"ftyp", f"Line MP4 missing ftyp header: {line_bytes[:16]!r}"
        last_line = page.evaluate("() => window.MacroDeskVideo._lastExport")
        assert last_line["duration"] == 6 and last_line["drawDuration"] == 4 and last_line["holdDuration"] == 2, f"Unexpected _lastExport: {last_line}"
        assert dlg.locator('button[data-vd-action="share"]').count() == 0, "Desktop export should not show mobile share button"

        dlg.locator("button.vd-close").click()
        dlg.wait_for(state="hidden", timeout=3000)

        # 2. Non-eligible charts (tables) omit Video on questions/inflation-control/index.html
        page.goto(f"{base_url}/questions/inflation-control/index.html", wait_until="networkidle")
        bad_table_videos = page.evaluate('''() => {
            let count = 0;
            document.querySelectorAll('figure').forEach(fig => {
                if (fig.querySelector('table') && fig.querySelector('button.fig-act-btn[data-fig-action="video"]')) {
                    count++;
                }
            });
            return count;
        }''')
        assert bad_table_videos == 0, f"Found {bad_table_videos} table figure(s) with Video button"

        # 3. Stacked column chart MP4 export on releases/cpi/library.html
        page.goto(f"{base_url}/releases/cpi/library.html", wait_until="networkidle")
        found_stacked = page.evaluate('''() => {
            const btns = Array.from(document.querySelectorAll('button.fig-act-btn[data-fig-action="video"]'));
            for (let i = 0; i < btns.length; i++) {
                const fig = btns[i].closest('figure');
                const dlBtn = fig && fig.querySelector('button.dl');
                const spec = dlBtn && typeof dlBtn._wqVideoSpec === 'function' ? dlBtn._wqVideoSpec() : null;
                if (spec && spec.type === 'stacked_column') {
                    btns[i].setAttribute('data-test-stacked', '1');
                    return spec.id;
                }
            }
            return null;
        }''')
        assert found_stacked, "Could not locate an eligible stacked_column chart on releases/cpi/library.html"
        page.locator('button[data-test-stacked="1"]').click()
        sdlg = page.locator("dialog.video-dialog[open]")
        sdlg.wait_for(state="visible", timeout=5000)

        sdlg.locator('input[name="vd-draw"]').fill("1")
        sdlg.locator('input[name="vd-draw"]').dispatch_event("change")
        sdlg.locator('input[name="vd-hold"]').fill("0")
        sdlg.locator('input[name="vd-hold"]').dispatch_event("change")

        with page.expect_download(timeout=45000) as sdl_info:
            sdlg.locator("button.vd-primary").click()
        sdl = sdl_info.value
        assert sdl.suggested_filename.endswith(".mp4"), f"Expected .mp4 download, got {sdl.suggested_filename}"
        stack_mp4 = out_dir / "stacked.mp4"
        sdl.save_as(str(stack_mp4))
        stack_bytes = stack_mp4.read_bytes()
        assert len(stack_bytes) > 4096, f"Stacked MP4 too small: {len(stack_bytes)}"
        assert stack_bytes[4:8] == b"ftyp", f"Stacked MP4 missing ftyp header: {stack_bytes[:16]!r}"
        last_stack = page.evaluate("() => window.MacroDeskVideo._lastExport")
        assert last_stack["duration"] == 1 and last_stack["drawDuration"] == 1 and last_stack["holdDuration"] == 0, f"Unexpected stacked _lastExport: {last_stack}"
        sdlg.locator("button.vd-close").click()
        sdlg.wait_for(state="hidden", timeout=3000)

        # 4. CES Jobs Market (lab/ces-industry-explorer): Style 1D Copy/PNG/Video/Dates & CSV
        page.goto(f"{base_url}/lab/ces-industry-explorer/index.html", wait_until="networkidle")
        assert page.locator('#scatter-footer-tools button[data-fig-action="copy"]').is_visible()
        assert page.locator('#scatter-footer-tools button[data-fig-action="png"]').is_visible()
        assert page.locator('#scatter-footer-tools button[data-fig-action="video"]').count() == 0
        with page.expect_download(timeout=15000) as sc_csv_info:
            page.locator("#dl-scatter-csv").click()
        assert sc_csv_info.value.suggested_filename.endswith(".csv")

        assert page.locator('#jobs-footer-tools button[data-fig-action="copy"]').is_visible()
        assert page.locator('#jobs-footer-tools button[data-fig-action="png"]').is_visible()
        assert page.locator('#jobs-footer-tools button[data-fig-action="video"]').is_visible()
        page.locator("#jobs-drawer-toggle").click()
        assert page.locator("#jobs-drawer").is_visible()
        with page.expect_download(timeout=15000) as jobs_csv_info:
            page.locator("#dl-jobs-csv").click()
        assert jobs_csv_info.value.suggested_filename.endswith(".csv")

        page.locator("#dl-jobs-video").click()
        cdlg = page.locator("dialog.video-dialog[open]")
        cdlg.wait_for(state="visible", timeout=5000)
        cdlg.locator('input[name="vd-draw"]').fill("1")
        cdlg.locator('input[name="vd-draw"]').dispatch_event("change")
        cdlg.locator('input[name="vd-hold"]').fill("0")
        cdlg.locator('input[name="vd-hold"]').dispatch_event("change")
        with page.expect_download(timeout=45000) as ces_vid_info:
            cdlg.locator("button.vd-primary").click()
        ces_mp4 = out_dir / "ces_jobs.mp4"
        ces_vid_info.value.save_as(str(ces_mp4))
        ces_bytes = ces_mp4.read_bytes()
        assert len(ces_bytes) > 4096 and ces_bytes[4:8] == b"ftyp"
        cdlg.locator("button.vd-close").click()
        cdlg.wait_for(state="hidden", timeout=3000)

        # 5. CPS Flows Monitor (lab/labor-market): Style 1D Copy/PNG/Video/Dates & CSV inside #history-dialog
        page.goto(f"{base_url}/lab/labor-market/index.html", wait_until="networkidle")
        page.locator('.tile.inspectable .history-open').first.click()
        hdlg = page.locator("#history-dialog[open]")
        hdlg.wait_for(state="visible", timeout=5000)
        assert hdlg.locator('button[data-fig-action="copy"]').is_visible()
        assert hdlg.locator('button[data-fig-action="png"]').is_visible()
        assert hdlg.locator('button[data-fig-action="video"]').is_visible()
        assert hdlg.locator("#history-drawer-toggle").is_visible()

        hdlg.locator("#history-drawer-toggle").click()
        assert hdlg.locator("#history-drawer").is_visible()
        with page.expect_download(timeout=15000) as lm_csv_info:
            hdlg.locator('#history-drawer button[name="csv"]').click()
        assert lm_csv_info.value.suggested_filename.endswith(".csv")

        hdlg.locator('button[data-fig-action="video"]').click()
        ldlg = page.locator("dialog.video-dialog[open]")
        ldlg.wait_for(state="visible", timeout=5000)
        ldlg.locator('input[name="vd-draw"]').fill("1")
        ldlg.locator('input[name="vd-draw"]').dispatch_event("change")
        ldlg.locator('input[name="vd-hold"]').fill("0")
        ldlg.locator('input[name="vd-hold"]').dispatch_event("change")
        with page.expect_download(timeout=45000) as lm_vid_info:
            ldlg.locator("button.vd-primary").click()
        lm_mp4 = out_dir / "labor_market.mp4"
        lm_vid_info.value.save_as(str(lm_mp4))
        lm_bytes = lm_mp4.read_bytes()
        assert len(lm_bytes) > 4096 and lm_bytes[4:8] == b"ftyp"
        ldlg.locator("button.vd-close").click()
        ldlg.wait_for(state="hidden", timeout=3000)
        assert hdlg.is_visible(), "#history-dialog should remain open after closing video dialog"
        hdlg.locator('button[name="close"]').click()
        hdlg.wait_for(state="hidden", timeout=3000)

        # Snapshot tile (non-matrix) hides Video and shows direct CSV button
        page.locator('.tile[data-slot="1"] .chart-title-open').click()
        hdlg.wait_for(state="visible", timeout=5000)
        assert not hdlg.locator('button[data-fig-action="video"]').is_visible()
        assert not hdlg.locator("#history-drawer-toggle").is_visible()
        assert hdlg.locator("#history-direct-csv").is_visible()
        with page.expect_download(timeout=15000) as snap_csv_info:
            hdlg.locator("#history-direct-csv").click()
        assert snap_csv_info.value.suggested_filename.endswith(".csv")
        hdlg.locator('button[name="close"]').click()
        hdlg.wait_for(state="hidden", timeout=3000)

        # 6. Labor's Share of Income (lab/labor-share): Style 1D Copy/PNG/Video + caption
        page.goto(f"{base_url}/lab/labor-share/index.html", wait_until="networkidle")
        assert page.locator("#btn-copy").is_visible()
        assert page.locator("#btn-png").is_visible()
        assert page.locator("#btn-video").is_visible()
        default_cap = page.locator("#chart-caption").text_content() or ""
        assert "BLS Major Sector Productivity" in default_cap and "Mike Konczal." in default_cap, f"Unexpected default caption: {default_cap}"

        page.locator("#btn-video").click()
        lsdlg = page.locator("dialog.video-dialog[open]")
        lsdlg.wait_for(state="visible", timeout=5000)
        assert lsdlg.locator('input[name="vd-title"]').input_value() == "Labor’s Share of Income"
        assert lsdlg.locator('input[name="vd-subtitle"]').is_visible()
        lsdlg.locator('input[name="vd-draw"]').fill("1")
        lsdlg.locator('input[name="vd-draw"]').dispatch_event("change")
        lsdlg.locator('input[name="vd-hold"]').fill("0")
        lsdlg.locator('input[name="vd-hold"]').dispatch_event("change")
        with page.expect_download(timeout=45000) as ls_vid_info:
            lsdlg.locator("button.vd-primary").click()
        ls_mp4 = out_dir / "labor_share.mp4"
        ls_vid_info.value.save_as(str(ls_mp4))
        ls_bytes = ls_mp4.read_bytes()
        assert len(ls_bytes) > 4096 and ls_bytes[4:8] == b"ftyp"
        lsdlg.locator("button.vd-close").click()
        lsdlg.wait_for(state="hidden", timeout=3000)

        # Custom annual measure (housing excluded) updates caption and opens video dialog cleanly
        page.locator("#btn-expert").click()
        page.locator("#expert-grid button", has_text="The whole economy").click()
        page.locator("#expert-grid button", has_text="Exclude housing sector (annual)").click()
        annual_cap = page.locator("#chart-caption").text_content() or ""
        assert "annual through 2025" in annual_cap, f"Expected annual caption update, got: {annual_cap}"
        page.locator("#btn-video").click()
        lsdlg2 = page.locator("dialog.video-dialog[open]")
        lsdlg2.wait_for(state="visible", timeout=5000)
        lsdlg2.locator("button.vd-close").click()
        lsdlg2.wait_for(state="hidden", timeout=3000)

        assert not errors, f"Browser console/page errors: {errors}"
        browser.close()
        print(json.dumps({
            "line_buttons": line_count,
            "line_mp4_bytes": len(line_bytes),
            "stacked_id": found_stacked,
            "stacked_mp4_bytes": len(stack_bytes),
            "ces_mp4_bytes": len(ces_bytes),
            "labor_mp4_bytes": len(lm_bytes),
            "labor_share_mp4_bytes": len(ls_bytes),
        }))

run()
"""

PLAYWRIGHT_MOBILE_SHARE_SCRIPT = r"""
import json, sys
from pathlib import Path
from playwright.sync_api import sync_playwright

base_url = sys.argv[1]
out_dir = Path(sys.argv[2])
errors = []

INIT_SCRIPT = '''
(() => {
  const origMatchMedia = window.matchMedia ? window.matchMedia.bind(window) : null;
  window.matchMedia = function (q) {
    if (q && q.indexOf("pointer: coarse") >= 0) {
      return {
        matches: true, media: q, onchange: null,
        addListener() {}, removeListener() {},
        addEventListener() {}, removeEventListener() {},
        dispatchEvent() { return false; }
      };
    }
    return origMatchMedia ? origMatchMedia(q) : {
      matches: false, media: q, onchange: null,
      addListener() {}, removeListener() {},
      addEventListener() {}, removeEventListener() {},
      dispatchEvent() { return false; }
    };
  };
  window.__shareCalls = [];
  window.__shareResults = [];
  Object.defineProperty(navigator, "canShare", {
    configurable: true,
    value: function (data) {
      return Boolean(data && data.files && data.files.length === 1);
    }
  });
  Object.defineProperty(navigator, "share", {
    configurable: true,
    value: function (data) {
      const file = data && data.files && data.files[0];
      window.__shareCalls.push({
        name: file ? file.name : null,
        type: file ? file.type : null,
        size: file ? file.size : 0
      });
      const next = window.__shareResults.length ? window.__shareResults.shift() : { ok: true };
      if (next.ok) return Promise.resolve();
      if (next.errorType === "DOMException") {
        return Promise.reject(new DOMException(next.message || "share error", next.name || "NotAllowedError"));
      }
      return Promise.reject(new TypeError(next.message || "share unsupported"));
    }
  });
})();
'''

def run():
    with sync_playwright() as p:
        browser = p.chromium.launch()
        context = browser.new_context(accept_downloads=True, viewport={"width": 390, "height": 844})
        context.add_init_script(INIT_SCRIPT)
        page = context.new_page()
        page.on("pageerror", lambda err: errors.append(f"pageerror: {err}"))
        page.on("console", lambda msg: errors.append(f"console.{msg.type}: {msg.text}") if msg.type == "error" else None)

        downloads = []
        page.on("download", lambda d: downloads.append(d))

        page.goto(f"{base_url}/releases/jobs/index.html", wait_until="networkidle")
        page.locator('button.fig-act-btn[data-fig-action="video"]').first.click()
        dlg = page.locator("dialog.video-dialog[open]")
        dlg.wait_for(state="visible", timeout=5000)

        dlg.locator('input[name="vd-draw"]').fill("1")
        dlg.locator('input[name="vd-draw"]').dispatch_event("change")
        dlg.locator('input[name="vd-hold"]').fill("0")
        dlg.locator('input[name="vd-hold"]').dispatch_event("change")

        # Scenario A: gesture timeout -> Share video succeeds -> Save file works -> title edit invalidates
        page.evaluate('''() => {
            window.__shareCalls = [];
            window.__shareResults = [
                { ok: false, errorType: 'DOMException', name: 'NotAllowedError', message: 'gesture expired' },
                { ok: true }
            ];
        }''')
        dlg.locator("button.vd-primary").click()
        share_btn = dlg.locator('button[data-vd-action="share"]')
        save_btn = dlg.locator('button[data-vd-action="save-file"]')
        share_btn.wait_for(state="visible", timeout=45000)
        assert len(downloads) == 0, f"Expected no automatic download on gesture timeout, got {len(downloads)}"
        assert save_btn.is_visible(), "Expected Save file button to be visible"
        assert dlg.locator("button.vd-primary").is_hidden(), "Expected Download video button to be hidden"
        status_a1 = dlg.locator(".vd-status").text_content() or ""
        assert "Video ready" in status_a1, f"Unexpected status after timeout: {status_a1}"

        share_btn.click()
        page.wait_for_function("() => window.__shareCalls.length === 2", timeout=5000)
        calls_a = page.evaluate("() => window.__shareCalls")
        assert calls_a[1]["type"] == "video/mp4" and calls_a[1]["name"].endswith(".mp4") and calls_a[1]["size"] > 4096, f"Unexpected share call: {calls_a}"
        status_a2 = dlg.locator(".vd-status").text_content() or ""
        assert "Opened the share sheet for" in status_a2, f"Unexpected status after share tap: {status_a2}"

        with page.expect_download(timeout=10000) as save_dl_info:
            save_btn.click()
        save_dl = save_dl_info.value
        assert save_dl.suggested_filename.endswith(".mp4"), f"Expected .mp4, got {save_dl.suggested_filename}"
        save_mp4 = out_dir / "mobile_save.mp4"
        save_dl.save_as(str(save_mp4))
        save_bytes = save_mp4.read_bytes()
        assert len(save_bytes) > 4096 and save_bytes[4:8] == b"ftyp", "Invalid MP4 from Save file"

        downloads.clear()
        dlg.locator('input[name="vd-title"]').fill("Edited title")
        dlg.locator('input[name="vd-title"]').dispatch_event("input")
        assert share_btn.count() == 0 and save_btn.count() == 0, "Editing title should clear ready export buttons"
        assert dlg.locator("button.vd-primary").is_visible(), "Editing title should restore Download video button"

        # Scenario B: AbortError keeps ready export available
        page.evaluate('''() => {
            window.__shareCalls = [];
            window.__shareResults = [
                { ok: false, errorType: 'DOMException', name: 'AbortError', message: 'canceled' }
            ];
        }''')
        dlg.locator("button.vd-primary").click()
        share_btn.wait_for(state="visible", timeout=45000)
        assert len(downloads) == 0, f"Expected no download on AbortError, got {len(downloads)}"
        assert save_btn.is_visible(), "Expected Save file button on AbortError"
        status_b = dlg.locator(".vd-status").text_content() or ""
        assert "Share canceled" in status_b, f"Unexpected status on AbortError: {status_b}"

        # Scenario C: fresh-tap navigator.share still fails with non-AbortError -> falls back to download
        dlg.locator('input[name="vd-title"]').fill("Edited title 2")
        dlg.locator('input[name="vd-title"]').dispatch_event("input")
        assert dlg.locator("button.vd-primary").is_visible()
        page.evaluate('''() => {
            window.__shareCalls = [];
            window.__shareResults = [
                { ok: false, errorType: 'DOMException', name: 'NotAllowedError', message: 'gesture expired' },
                { ok: false, errorType: 'TypeError', message: 'share unsupported' }
            ];
        }''')
        dlg.locator("button.vd-primary").click()
        share_btn.wait_for(state="visible", timeout=45000)
        with page.expect_download(timeout=10000) as fb_dl_info:
            share_btn.click()
        fb_dl = fb_dl_info.value
        assert fb_dl.suggested_filename.endswith(".mp4"), f"Expected .mp4, got {fb_dl.suggested_filename}"
        fb_mp4 = out_dir / "mobile_fallback.mp4"
        fb_dl.save_as(str(fb_mp4))
        fb_bytes = fb_mp4.read_bytes()
        assert len(fb_bytes) > 4096 and fb_bytes[4:8] == b"ftyp", "Invalid MP4 from fallback download"
        dlg.locator("button.vd-primary").wait_for(state="visible", timeout=5000)
        assert share_btn.count() == 0

        assert not errors, f"Browser console/page errors: {errors}"
        browser.close()
        print(json.dumps({
            "save_bytes": len(save_bytes),
            "fallback_bytes": len(fb_bytes),
        }))

run()
"""


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {
        **http.server.SimpleHTTPRequestHandler.extensions_map,
        ".mjs": "text/javascript",
    }

    def log_message(self, format, *args):
        return


class _ThreadingTCPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


class VideoExportStaticTests(unittest.TestCase):
    def test_video_script_and_vendored_mediabunny_exist_and_match_sha256(self):
        self.assertTrue((SITE / "video-export.js").is_file(), "Missing public/site/video-export.js")
        mb = SITE / "vendor" / "mediabunny.min.mjs"
        self.assertTrue(mb.is_file(), "Missing public/site/vendor/mediabunny.min.mjs")
        self.assertTrue((SITE / "vendor" / "MEDIABUNNY-LICENSE").is_file(), "Missing MEDIABUNNY-LICENSE")

        sums_text = (SITE / "vendor" / "SHA256SUMS").read_text(encoding="utf-8")
        digest = hashlib.sha256(mb.read_bytes()).hexdigest()
        expected_line = f"{digest}  site/vendor/mediabunny.min.mjs"
        self.assertIn(expected_line, sums_text, "mediabunny.min.mjs digest missing or mismatched in SHA256SUMS")

    def test_assemble_wires_video_export_and_vendor(self):
        shared_names = [name for name, _ in assemble.SHARED_ASSET_FILES]
        vendor_names = [name for name, _ in assemble.VENDOR_FILES]
        self.assertIn("video-export.js", shared_names)
        self.assertIn("mediabunny.min.mjs", vendor_names)

    def test_rebuilt_pages_and_hashed_assets_include_video_export(self):
        for rel in (
            "releases/jobs/index.html",
            "releases/cpi/index.html",
            "questions/inflation-control/index.html",
            "lab/labor-share/index.html",
        ):
            p = PUBLIC / rel
            self.assertTrue(p.is_file(), f"Missing published page {rel}")
            self.assertIn("video-export.js", p.read_text(encoding="utf-8"), f"{rel} missing video-export.js")

        ve_copies = list((PUBLIC / "assets").glob("*/video-export.js"))
        self.assertTrue(ve_copies, "No public/assets/*/video-export.js found after rebuild-site")


class VideoExportBrowserTests(unittest.TestCase):
    def setUp(self):
        handler = functools.partial(_QuietHandler, directory=str(PUBLIC))
        self.server = _ThreadingTCPServer(("127.0.0.1", 0), handler)
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def test_end_to_end_video_dialog_controls_and_mp4_exports(self):
        py_bin = sys.executable
        check = subprocess.run([py_bin, "-c", "import playwright"], capture_output=True)
        if check.returncode != 0:
            py_bin = shutil.which("python3") or ""
            if not py_bin or subprocess.run([py_bin, "-c", "import playwright"], capture_output=True).returncode != 0:
                raise unittest.SkipTest("Playwright not installed in .venv or python3")

        base_url = f"http://127.0.0.1:{self.port}"
        with tempfile.TemporaryDirectory() as tmpdir:
            res = subprocess.run(
                [py_bin, "-c", PLAYWRIGHT_E2E_SCRIPT, base_url, tmpdir],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(
                res.returncode,
                0,
                f"Playwright video export test failed:\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}",
            )
            info = json.loads(res.stdout.strip().splitlines()[-1])
            self.assertGreaterEqual(info["line_buttons"], 1)
            self.assertGreater(info["line_mp4_bytes"], 4096)
            self.assertGreater(info["stacked_mp4_bytes"], 4096)
            self.assertGreater(info["ces_mp4_bytes"], 4096)
            self.assertGreater(info["labor_mp4_bytes"], 4096)
            self.assertGreater(info["labor_share_mp4_bytes"], 4096)

    def test_mobile_share_fallback_on_gesture_timeout(self):
        py_bin = sys.executable
        check = subprocess.run([py_bin, "-c", "import playwright"], capture_output=True)
        if check.returncode != 0:
            py_bin = shutil.which("python3") or ""
            if not py_bin or subprocess.run([py_bin, "-c", "import playwright"], capture_output=True).returncode != 0:
                raise unittest.SkipTest("Playwright not installed in .venv or python3")

        base_url = f"http://127.0.0.1:{self.port}"
        with tempfile.TemporaryDirectory() as tmpdir:
            res = subprocess.run(
                [py_bin, "-c", PLAYWRIGHT_MOBILE_SHARE_SCRIPT, base_url, tmpdir],
                capture_output=True,
                text=True,
                timeout=120,
            )
            self.assertEqual(
                res.returncode,
                0,
                f"Playwright mobile share fallback test failed:\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}",
            )
            info = json.loads(res.stdout.strip().splitlines()[-1])
            self.assertGreater(info["save_bytes"], 4096)
            self.assertGreater(info["fallback_bytes"], 4096)


if __name__ == "__main__":
    unittest.main()
