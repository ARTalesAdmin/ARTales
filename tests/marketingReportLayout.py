"""Chromium layout gate for the actual built D4 page with synthetic admin identities."""
import os
from pathlib import Path
from playwright.sync_api import sync_playwright

BASE = os.environ["MARKETING_FIXTURE_URL"]
OUT = Path("marketing-layout-artifacts")
OUT.mkdir(exist_ok=True)
QUERY = "?from=2026-12-01&to=2026-12-28"

with sync_playwright() as pw:
    browser = pw.chromium.launch(headless=True)
    for locale, title in [("CS", "Marketingová analytika"), ("EN", "Marketing analytics")]:
        name, value = os.environ["MARKETING_FIXTURE_" + locale].split("=", 1)
        for theme in ("light", "dark"):
            for width in (1440, 390, 320):
                ctx = browser.new_context(viewport={"width": width, "height": 900}, color_scheme=theme, service_workers="block")
                ctx.add_cookies([{"name": name, "value": value, "domain": "127.0.0.1", "path": "/"},
                                 {"name": "artales_theme", "value": theme, "domain": "127.0.0.1", "path": "/"}])
                ctx.add_init_script(f'localStorage.setItem("artales-theme", "{theme}")')
                # No external traffic or credentials: only the local built app.
                ctx.route("**/*", lambda route: route.continue_() if route.request.url.startswith("http://127.0.0.1:47462/") else route.abort())
                page = ctx.new_page()
                response = page.goto(BASE + QUERY, wait_until="domcontentloaded", timeout=45000)
                assert response and response.status == 200, page.url
                root = page.locator("[data-marketing-report]")
                root.wait_for(state="visible", timeout=15000)
                page.wait_for_function("getComputedStyle(document.querySelector('[data-marketing-report]')).display === 'grid'", timeout=15000)
                page.wait_for_function("(theme) => document.documentElement.dataset.artalesTheme === theme", arg=theme, timeout=15000)
                page.screenshot(path=str(OUT / f"{locale}-{theme}-{width}.png"), full_page=True, timeout=15000)
                assert root.locator("h1").inner_text() == title
                assert page.locator("html").get_attribute("data-artales-theme") == theme, (locale, theme, width, page.locator("html").get_attribute("data-artales-theme"))
                assert root.locator("[data-marketing-metrics] article").count() == 9
                assert root.locator("[data-marketing-table]").count() == 3
                assert root.locator('input[name="from"]').input_value() == "2026-12-01"
                assert root.locator('input[name="to"]').input_value() == "2026-12-28"
                assert root.get_by_role("link", name="Stáhnout CSV" if locale == "CS" else "Download CSV").get_attribute("href") == "/member/admin/marketing/export?from=2026-12-01&to=2026-12-28"
                checks = root.evaluate("""root => {
                  const r = root.getBoundingClientRect(), bad = [];
                  for (const el of root.querySelectorAll('section, article, form, input, [data-marketing-table]')) {
                    const b = el.getBoundingClientRect();
                    if (b.left < r.left - 2 || b.right > r.right + 2) bad.push(el.tagName + ': outside report');
                  }
                  for (const el of root.querySelectorAll('article, form, input')) {
                    if (el.scrollWidth > el.clientWidth + 3) bad.push(el.tagName + ': overflow');
                  }
                  const daily = root.querySelector('[data-marketing-table="daily"]');
                  const header = daily.querySelector('thead th');
                  return {bad, right:r.right, viewport:innerWidth, dailyScroll:daily.scrollHeight>daily.clientHeight,
                    sticky:getComputedStyle(header).position, grid:getComputedStyle(root.querySelector('[data-marketing-metrics]')).gridTemplateColumns,
                    theme:getComputedStyle(root).getPropertyValue('--artales-internal-surface').trim()};
                }""")
                assert not checks["bad"], checks
                assert checks["right"] <= checks["viewport"] + 2, checks
                assert checks["dailyScroll"] and checks["sticky"] == "sticky", checks
                assert checks["theme"], checks
                cols = checks["grid"].split()
                assert len(cols) <= (2 if width <= 390 else 3), checks
                if width <= 390:
                    assert root.locator('[data-marketing-table="sources"]').evaluate("(el) => el.scrollWidth > el.clientWidth")
                assert root.locator('[data-marketing-table="daily"] thead th').first.is_visible()
                # Focusable scroll regions provide keyboard access without changing table semantics.
                source = root.locator('[data-marketing-table="sources"]')
                source.focus()
                assert source.evaluate("(el) => el === document.activeElement")
                print(f"PASS Chromium {locale} {theme} {width}px: {checks}", flush=True)
                ctx.close()
    browser.close()
