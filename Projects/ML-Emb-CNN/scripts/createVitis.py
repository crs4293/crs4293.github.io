# Creates the Vitis workspace in vitis/: platform from vivado/system.xsa and the ARM app from sw/main.c.
#     cd "~/Documents/Embedded System"
#     vitis -s scripts/createVitis.py
import os
import shutil
import vitis

root = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
# Vitis can't handle spaces in paths ("Embedded System"), so it works through a link without one
if " " in root:
    link = os.path.expanduser("~/.local/share/embeddedSystem")
    os.makedirs(os.path.dirname(link), exist_ok=True)
    if os.path.lexists(link):
        os.remove(link)
    os.symlink(root, link)
    root = link
workspace = os.path.join(root, "vitis")
if os.path.isdir(workspace):
    shutil.rmtree(workspace)
xsa = os.path.join(root, "vivado", "system.xsa")

client = vitis.create_client()
client.set_workspace(workspace)

platform = client.create_platform_component(
    name="cnnPlatform",
    hw_design=xsa,
    os="standalone",
    cpu="ps7_cortexa9_0",
    domain_name="standaloneA9",
)
platform.build()

xpfm = client.find_platform_in_repos("cnnPlatform")
app = client.create_app_component(name="cnnApp", platform=xpfm, domain="standaloneA9")
app.import_files(from_loc=os.path.join(root, "sw"), files=["main.c"], dest_dir_in_cmp="src")
app.build()

vitis.dispose()
