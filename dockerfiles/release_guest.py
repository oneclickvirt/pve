"""Resolve a checksum-verifiable runtime guest from a GitHub Release."""
import json
import urllib.error
import urllib.parse
import urllib.request

from release_assets import Publisher


REPOSITORY = 'oneclickvirt/pve_kvm_images'


def release_by_tag(tag, credential=None):
    path = '/repos/' + REPOSITORY + '/releases/tags/' + urllib.parse.quote(tag, safe='')
    if credential:
        return Publisher(REPOSITORY, credential).request(path)

    request = urllib.request.Request(
        'https://api.github.com' + path,
        headers={'Accept': 'application/vnd.github+json', 'User-Agent': 'oneclickvirt-pve-validation'})
    try:
        with urllib.request.urlopen(request, timeout=90) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        body = error.read().decode('utf-8', 'replace').lower()
        if error.code == 403 and 'rate limit' in body:
            raise RuntimeError(
                'GitHub API anonymous rate limit exceeded. Set GH_TOKEN or GITHUB_TOKEN and retry.') from error
        raise
