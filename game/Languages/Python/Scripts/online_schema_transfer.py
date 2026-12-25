import requests
import os

# Get the directory of this script
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))

# Put schemas inside your repo relative to the script
API_SCHEMA_PATH = os.path.join(SCRIPT_DIR, "../../../../.github/workflows/schemas")  # now it's ./schemas next to your script

# GitHub API folder.
OPEN_CLOUD_APIS_GITHUB_RAW_URL = "https://api.github.com/repos/Roblox/creator-docs/contents/content/en-us/reference/cloud"

def fetch(url, path=""):
    response = requests.get(url)
    response.raise_for_status()
    items = response.json()

    for item in items:
        t = item["type"]
        name = item["name"]

        if t == "file" and name.endswith(".json"):
            full_path = os.path.join(API_SCHEMA_PATH, path)
            os.makedirs(full_path, exist_ok=True)
            download_url = item["download_url"]
            data = requests.get(download_url).text
            with open(os.path.join(full_path, name), "w", encoding="utf-8") as f:
                f.write(data)
            print(f"Downloaded {path}/{name}")

        elif t == "dir":
            fetch(item["url"], os.path.join(path, name))

if __name__ == "__main__":
    print("Clearing existing schema directory...")
    if os.path.exists(API_SCHEMA_PATH):
        import shutil
        shutil.rmtree(API_SCHEMA_PATH)
    os.makedirs(API_SCHEMA_PATH, exist_ok=True)

    print("Fetching directory structure...")
    fetch(OPEN_CLOUD_APIS_GITHUB_RAW_URL)
    print("Done syncing JSON schemas.")