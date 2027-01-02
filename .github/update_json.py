import json
import plistlib
import re
import requests
import os
from datetime import datetime

def prepare_description(text):
    text = re.sub('<[^<]+?>', '', text) # Remove HTML tags
    text = re.sub(r'#{1,6}\s?', '', text) # Remove markdown header tags
    text = re.sub(r'\*{2}', '', text) # Remove all occurrences of two consecutive asterisks
    text = re.sub(r'(?<=\r|\n)-', '•', text) # Only replace - with • if it is preceded by \r or \n
    text = re.sub(r'`', '"', text) # Replace ` with "
    text = re.sub(r'\r\n\r\n', '\r \n', text) # Replace \r\n\r\n with \r \n (avoid incorrect display of the description regarding paragraphs)
    return text

def fetch_latest_release(repo_url, is_nightly: bool):
    api_url = f"https://api.github.com/repos/{repo_url}/releases"
    headers = {
        "Accept": "application/vnd.github+json",
    }
    try:
        response = requests.get(api_url, headers=headers)
        response.raise_for_status()
        releases = response.json()
        latest_release = next((
            release for release in releases
            if (release["tag_name"] == "nightly") == is_nightly
        ), None)
        return [latest_release] if latest_release else []
    except requests.RequestException as e:
        print(f"Error fetching releases: {e}")
        raise

def get_file_size(url):
    try:
        response = requests.head(url)
        response.raise_for_status()
        return int(response.headers.get('Content-Length', 0))
    except requests.RequestException as e:
        print(f"Error getting file size: {e}")
        return 194586

def update_json_file_release(repo_url, json_file, latest_release):
    if isinstance(latest_release, list) and latest_release:
        latest_release = latest_release[0]
    else:
        print("Error getting latest release")
        return

    try:
        apps_json_url = f"https://github.com/{repo_url}/releases/download/1.0/apps.json"
        response = requests.get(apps_json_url)
        response.raise_for_status()
        data = response.json()
    except json.JSONDecodeError as e:
        print(f"Error reading JSON file: {e}")
        data = {"apps": []}
        raise

    app = data["apps"][0]

    with open("LiveContainer/Info.plist", 'rb') as infile:
        info_plist = plistlib.load(infile)
    full_version = info_plist["CFBundleVersion"]

    tag = latest_release["tag_name"]
    version = re.search(r"(\d+\.\d+\.\d+)", full_version).group(1)
    version_date = latest_release["published_at"]
    date_obj = datetime.strptime(version_date, "%Y-%m-%dT%H:%M:%SZ")

    description = latest_release["body"]
    description = prepare_description(description)

    assets = latest_release.get("assets", [])
    download_url = None
    size = None
    for asset in assets:
        if asset["name"] == f"LiveContainer.ipa":
            download_url = asset["browser_download_url"]
            size = asset["size"]
            break

    if download_url is None or size is None:
        print("Error: IPA file not found in release assets.")
        return

    version_entry = {
        "version": version,
        "date": version_date,
        "localizedDescription": description,
        "downloadURL": download_url,
        "size": size
    }

    duplicate_entries = [item for item in app["versions"] if item["version"] == version]
    if duplicate_entries:
        app["versions"].remove(duplicate_entries[0])

    app["versions"].insert(0, version_entry)

    app.update({
        "version": version,
        "versionDate": version_date,
        "versionDescription": description,
        "downloadURL": download_url,
        "size": size
    })

    if "news" not in data:
        data["news"] = []

    news_identifier = f"release-{full_version}"
    date_string = date_obj.strftime("%d/%m/%y")
    news_entry = {
        "appID": "com.kdt.livecontainer",
        "caption": f"Update of LiveContainer just got released!",
        "date": latest_release["published_at"],
        "identifier": news_identifier,
        "imageURL": "https://raw.githubusercontent.com/LiveContainer/LiveContainer/main/screenshots/release.png",
        "notify": True,
        "tintColor": "#0784FC",
        "title": f"{full_version} - LiveContainer  {date_string}",
        "url": f"https://github.com/LiveContainer/LiveContainer/releases/tag/{tag}"
    }

    news_entry_exists = any(item["identifier"] == news_identifier for item in data["news"])
    if not news_entry_exists:
        data["news"].append(news_entry)

    try:
        with open(json_file, "w") as file:
            json.dump(data, file, indent=2)
        print("JSON file updated successfully.")
    except IOError as e:
        print(f"Error writing to JSON file: {e}")
        raise

def update_json_file_nightly(json_file, nightly_release):
    if isinstance(nightly_release, list) and nightly_release:
        nightly_release = next((item for item in nightly_release if item["tag_name"] == "nightly"), None)
    else:
        print("Error getting nightly release")
        return

    try:
        with open(json_file, "r") as file:
            data = json.load(file)
    except json.JSONDecodeError as e:
        print(f"Error reading JSON file: {e}")
        data = {"apps": []}
        raise

    app = data["apps"][0]

    with open("LiveContainer/Info.plist", 'rb') as infile:
        info_plist = plistlib.load(infile)
    full_version = info_plist["CFBundleVersion"]
    tag = nightly_release["tag_name"]
    version = re.search(r"(\d+\.\d+\.\d+)", full_version).group(1)
    version_date = nightly_release["published_at"]
    date_obj = datetime.strptime(version_date, "%Y-%m-%dT%H:%M:%SZ")

    nightly_link = os.environ.get("NIGHTLY_LINK", "")
    commit_sha = os.environ.get("commit_sha", "")[:7]
    commit_msg = os.environ.get("commit_msg", "").strip()

    description = f"""\
Nightly build from [{commit_sha}](https://github.com/LiveContainer/LiveContainer/commit/{commit_sha}):\
 {commit_msg}

This is a nightly release [created automatically with GitHub Actions workflow]({nightly_link}).
"""
    description = prepare_description(description)

    assets = nightly_release.get("assets", [])
    download_url = None
    size = None
    for asset in assets:
        if asset["name"] == f"LiveContainer.ipa":
            download_url = asset["browser_download_url"]
            size = asset["size"]
            break

    if download_url is None or size is None:
        print("Error: IPA file not found in release assets.")
        return

    version_entry = {
        "version": version,
        "date": version_date,
        "localizedDescription": description,
        "downloadURL": download_url,
        "size": size,
        "commit": commit_sha,
        "headline": commit_msg
    }

    app["versions"].clear()
    app["versions"].append(version_entry)

    app.update({
        "version": version,
        "versionDate": version_date,
        "versionDescription": description,
        "downloadURL": download_url,
        "size": size,
        "commit": commit_sha,
        "headline": commit_msg
    })

    data["news"] = []

    try:
        with open(json_file, "w") as file:
            json.dump(data, file, indent=2)
        print("JSON file updated successfully.")
    except IOError as e:
        print(f"Error writing to JSON file: {e}")
        raise

def update_json_file_release_ss_lc(repo_url, json_file, latest_release, is_nightly: bool):
    if isinstance(latest_release, list) and latest_release:
        latest_release = latest_release[0]
    else:
        print("Error getting latest release")
        return

    try:
        apps_json_url = f"https://github.com/{repo_url}/releases/download/1.0/apps_ss_lc.json"
        response = requests.get(apps_json_url)
        response.raise_for_status()
        data = response.json()
    except json.JSONDecodeError as e:
        print(f"Error reading JSON file: {e}")
        data = {"apps": []}
        raise

    app = data["apps"][0]

    with open("LiveContainer/Info.plist", 'rb') as infile:
        info_plist = plistlib.load(infile)
    full_version = info_plist["CFBundleVersion"]

    tag = latest_release["tag_name"]
    version = re.search(r"(\d+\.\d+\.\d+)", full_version).group(1)
    version_date = latest_release["published_at"]
    date_obj = datetime.strptime(version_date, "%Y-%m-%dT%H:%M:%SZ")

    commit_sha = os.environ.get("commit_sha", "")[:7]
    commit_msg = os.environ.get("commit_msg", "").strip()

    description = f"""\
Nightly build from [{commit_sha}](https://github.com/LiveContainer/LiveContainer/commit/{commit_sha}):\
 {commit_msg}
    """
    assets = latest_release.get("assets", [])
    download_url = None
    size = None
    for asset in assets:
        if asset["name"] == f"LiveContainer+SideStore.ipa":
            download_url = asset["browser_download_url"]
            size = asset["size"]
            break

    if download_url is None or size is None:
        print("Error: IPA file not found in release assets.")
        return

    version_entry = {
        "version": version,
        "date": version_date,
        "localizedDescription": description,
        "downloadURL": download_url,
        "size": size
    }

    if not is_nightly:
        duplicate_entries = [item for item in app["versions"] if item["version"] == version]
        if duplicate_entries:
            app["versions"].remove(duplicate_entries[0])

        app["versions"].insert(0, version_entry)

        app.update({
            "version": version,
            "versionDate": version_date,
            "versionDescription": description,
            "downloadURL": download_url,
            "size": size
        })
        channels = app['releaseChannels']
        for channel in channels:
            if channel['track'] != 'stable':
                continue
            channel['releases'] = app["versions"]


        if "news" not in data:
            data["news"] = []

        news_identifier = f"release-{full_version}"
        date_string = date_obj.strftime("%d/%m/%y")
        news_entry = {
            "appID": "com.kdt.livecontainer",
            "caption": f"Update of LiveContainer just got released!",
            "date": latest_release["published_at"],
            "identifier": news_identifier,
            "imageURL": "https://raw.githubusercontent.com/LiveContainer/LiveContainer/main/screenshots/release.png",
            "notify": True,
            "tintColor": "#0784FC",
            "title": f"{full_version} - LiveContainer  {date_string}",
            "url": f"https://github.com/LiveContainer/LiveContainer/releases/tag/{tag}"
        }

        news_entry_exists = any(item["identifier"] == news_identifier for item in data["news"])
        if not news_entry_exists:
            data["news"].append(news_entry)
    else:
        channels = app['releaseChannels']
        for channel in channels:
            if channel['track'] != 'nightly':
                continue
            channel['releases'] = [version_entry]
    try:
        with open(json_file, "w") as file:
            json.dump(data, file, indent=2)
        print("JSON file updated successfully.")
    except IOError as e:
        print(f"Error writing to JSON file: {e}")
        raise


def main():
    repo_url = "LiveContainer/LiveContainer"
    is_nightly = "NIGHTLY_LINK" in os.environ

    try:
        fetched_data_latest = fetch_latest_release(repo_url, is_nightly)
        if is_nightly:
            json_file = "./.github/apps_nightly.json"
            update_json_file_nightly(json_file, fetched_data_latest)
            update_json_file_release_ss_lc(repo_url, "./.github/apps_ss_lc.json", fetched_data_latest, True)
        else:
            json_file = "./.github/apps.json"
            update_json_file_release(repo_url, json_file, fetched_data_latest)
            update_json_file_release_ss_lc(repo_url, "./.github/apps_ss_lc.json", fetched_data_latest, False)
    except Exception as e:
        print(f"An error occurred: {e}")
        raise


def publish_guo2():
    token=os.environ.get("GITHUB_TOKEN")
    if not token: return
    h={"Authorization":f"Bearer {token}","Accept":"application/vnd.github+json"}
    r=requests.get("https://api.github.com/repos/ul86/LiveContainer/releases/tags/guo-2",headers=h)
    if r.status_code==200:
        print("guo-2 exists"); return
    body="LiveContainer guoguo-2 发行\n\n自上次发行以来新增与修复：\n\n新增\n- 分屏嫁接：照 zContainer 原版嫁接双应用分屏（上下分屏、分隔条拖动、Dock 切换），注意可移植性、留移植清单\n- 分屏外围：选应用图标网格 + 深色 sheet、下半屏内嵌面板、胶囊自动亮、长按默认多任务开关、Face ID 拦截、Home 悬浮钮、Dock 震动\n- 轻档保活：静音音频保活（开关默认关、只在后台跑），退出 LC 不易被杀后台\n- 复合画中画：分屏双应用缩进同一个系统 PiP 小窗，桌面可看\n- 记住分屏伙伴：缩小后点开任一个自动回到分屏原位；拖分隔条到边或长按菜单退出分屏\n- 版本号标识：设置页显示 guoguo-1 / guoguo-2，后续简单递增\n- 软件源列表去上限：去掉 50 个上限，滚动懒加载全部应用（合并源 417 个可完整滚动）\n\n修复（guoguo-1 / guoguo-2）\n- 竖屏分屏内视频全屏：另一半最小化进 Dock、本应用横屏占满，退出恢复分屏\n- 复合 PiP 点开变单应用 / 下半客体双倍宽溢出\n- 分屏加第三应用布局乱：Dock 点其他应用换入下半屏替换\n- 复合 PiP 黑背景、恢复动画不同步、竖屏错位\n- 源页切回空白；源看到一半切走再返回，固定到刚才浏览位置\n- TweakLoader 签名防回退：签名跳过 TweakLoader.dylib，启动核对链接重建\n\n普通版下载 LiveContainer.ipa。guoguo-3 尚未发行。"
    r=requests.post("https://api.github.com/repos/ul86/LiveContainer/releases",headers=h,json={"tag_name":"guo-2","name":"Guo-2","body":body})
    r.raise_for_status(); rel=r.json()
    z=requests.get("https://nightly.link/ul86/LiveContainer/actions/runs/53171808742/LiveContainer.ipa.zip"); z.raise_for_status()
    import zipfile,io
    ipa=zipfile.ZipFile(io.BytesIO(z.content)).read("LiveContainer.ipa")
    up=rel["upload_url"].split("{")[0]+"?name=LiveContainer.ipa"
    r=requests.post(up,headers={**h,"Content-Type":"application/octet-stream"},data=ipa); r.raise_for_status()
    print("guo-2 published",rel["html_url"])

if __name__ == "__main__":
    publish_guo2()
    main()
