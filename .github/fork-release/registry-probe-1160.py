"""Read the 41 approved original-ID nupkgs from the authenticated GitHub NuGet feed."""
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
import os
from pathlib import Path
import urllib.error
import urllib.parse
import urllib.request
from xml.etree import ElementTree as ET
import zipfile


OWNER = 'marius-bughiu'
HOST = 'nuget.pkg.github.com'


def get(url, credentials):
    location = urllib.parse.urlsplit(url)
    if location.scheme != 'https' or location.hostname != HOST:
        raise ValueError('Unexpected URL in the GitHub NuGet service index')
    request = urllib.request.Request(url, headers={'User-Agent': 'Forever-CLR-package-readback'})
    # HTTP redirects may point to a signed object store URL. Authorization is only
    # placed on this initial request to the GitHub Packages endpoint.
    request.add_unredirected_header('Authorization', 'Basic ' + credentials)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def package_base(resources):
    for resource in resources:
        types = resource.get('@type', [])
        if isinstance(types, str):
            types = [types]
        if any(t.startswith('PackageBaseAddress/') for t in types):
            return resource['@id'].rstrip('/')
    raise ValueError('GitHub NuGet index did not expose a PackageBaseAddress resource')


def verify(item, base, credentials):
    name, version = item['id'], item['version']
    lower_name, lower_version = name.lower(), version.lower()
    try:
        index = json.loads(get(f'{base}/{lower_name}/index.json', credentials))
        if lower_version not in [v.lower() for v in index['versions']]:
            raise ValueError('version absent from V3 version list')
        data = get(f'{base}/{lower_name}/{lower_version}/{lower_name}.{lower_version}.nupkg', credentials)
        sha = hashlib.sha256(data).hexdigest()
        if sha != item['sha256']:
            raise ValueError(f'expected SHA-256 {item["sha256"]}; received {sha}')
        with zipfile.ZipFile(io.BytesIO(data)) as package:
            [nuspec] = [n for n in package.namelist() if n.lower().endswith('.nuspec')]
            metadata = ET.fromstring(package.read(nuspec)).find('{*}metadata')
            if metadata is None or metadata.findtext('{*}id') != name or metadata.findtext('{*}version') != version:
                raise ValueError('nuspec ID/version mismatch')
        return True, f'{name} {version} {sha}'
    except urllib.error.HTTPError as error:
        # Keep HTTP status, suppress URLs and credential-bearing response bodies.
        return False, f'{name} {version} HTTP {error.code}'
    except (ValueError, KeyError, OSError, zipfile.BadZipFile) as error:
        return False, f'{name} {version} {type(error).__name__}: {error}'


def main():
    expected = json.loads(Path(__file__).with_suffix('.json').read_text())['original_packages']
    if len(expected) != 41 or len({p['id'].lower() for p in expected}) != 41:
        raise ValueError('The approved original-ID inventory comprises 41 unique NuGet IDs')
    credentials = base64.b64encode((os.environ['GITHUB_ACTOR'] + ':' + os.environ['PACKAGES_READ_TOKEN']).encode()).decode()
    base = package_base(json.loads(get(f'https://{HOST}/{OWNER}/index.json', credentials))['resources'])
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(lambda p: verify(p, base, credentials), expected))
    for ok, message in results:
        print(('verified ' if ok else 'failed ') + message, flush=True)
    total = sum(ok for ok, message in results)
    print(f'{total}/{len(expected)} original package versions, nupkg SHA-256s and nuspec identities verified.')
    if total != len(expected):
        raise SystemExit(1)


if __name__ == '__main__':
    main()
