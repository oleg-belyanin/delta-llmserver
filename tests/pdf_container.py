"""Run in the offline Open WebUI container, see INSTALL.md."""
import asyncio
import os
import runpy

if os.environ.get("DATABASE_URL") != "sqlite:////tmp/owui-test.db":
    raise RuntimeError("Run only with the disposable test database")

import open_webui.config  # run the bundled database migrations before inserting the fixture

from open_webui.models.files import FileForm, Files


async def main():
    handler = runpy.run_path("/filter.py")["Filter"]()
    document = FileForm(id="fixture", filename="test.pdf", path="/test.pdf", meta={}, data={})
    assert await Files.insert_new_file("owner", document)

    async def request(user):
        body = {"files": [{"id": "fixture", "name": "test.pdf"}],
                "messages": [{"role": "user", "content": "question"}]}
        return await handler.inlet(body, {"id": user, "role": "user"})

    try:
        await request("other")
    except ValueError as exc:
        assert "Нет доступа" in str(exc)
    else:
        raise AssertionError("foreign file was accepted")

    for result in await asyncio.gather(request("owner"), request("owner")):
        parts = result["messages"][0]["content"]
        assert parts[-1]["image_url"]["url"].startswith("data:image/png;base64,")
    handler.valves.dpi = 1200
    try:
        await request("owner")
    except ValueError as exc:
        assert "размер" in str(exc)
    else:
        raise AssertionError("pixel limit failed")
    print("PDF access, concurrent render and pixel limit OK")


asyncio.run(main())
