"""OpenAI/KMA key sync with the web server. No redirects, proxies or logging of keys."""

import json
import math
import re
import urllib.error
import urllib.parse
import urllib.request

from malbut_agent_server.service_keys import HEALTH_STATES, valid_key

SERVICES = ('openai', 'kma')
_MODEL = re.compile(r'[A-Za-z0-9_.:-]{1,100}')
_CODE = re.compile(r'[a-z0-9_]{1,64}')


class ServiceKeySyncError(RuntimeError):
    def __init__(self, code='upload_failed', *, blocked=False):
        super().__init__(code)
        self.code, self.blocked = code, blocked


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class HomecamServiceKeyClient:
    """HTTPS-only service key sync client without redirects or proxy inheritance."""

    def __init__(self, *, base_url, device_id, device_token, allowed_hosts, timeout_s=10):
        if (not isinstance(device_id, str) or not device_id.strip() or len(device_id) > 200
                or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._:-]{0,127}', device_id)):
            raise ValueError('invalid device identifier')
        parsed = urllib.parse.urlsplit(base_url)
        if (parsed.scheme != 'https' or parsed.hostname not in allowed_hosts
                or parsed.username or parsed.password or parsed.port not in {None, 443}
                or parsed.path not in {'', '/'} or parsed.query or parsed.fragment):
            raise ValueError('approved HTTPS origin required')
        if (not isinstance(device_token, str) or not device_token
                or any(c.isspace() for c in device_token)):
            raise ValueError('invalid device token')
        if (isinstance(timeout_s, bool) or not isinstance(timeout_s, (int, float))
                or not math.isfinite(timeout_s) or timeout_s <= 0):
            raise ValueError('timeout_s must be finite and positive')
        self._url = base_url.rstrip('/') + '/api/device/v1/service-keys'
        self._token, self._timeout = device_token, timeout_s
        self._device_id = device_id
        self._opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())

    def sync(self, known, model, health):
        """known {openai: n, kma: n}, the OpenAI model, health {service: (state, code)}
        → {service: (keyVersion, changed, apiKey)}; apiKey None with changed=True means deleted."""
        body = {
            'known': {name: int(known.get(name, 0)) for name in SERVICES},
            'models': {'openai': model if isinstance(model, str) and _MODEL.fullmatch(model) else None},
            'health': {
                name: {'state': state, 'code': code if isinstance(code, str) and _CODE.fullmatch(code) else None}
                for name, (state, code) in health.items() if state in HEALTH_STATES
            },
        }
        request = urllib.request.Request(self._url, data=json.dumps(body, separators=(',', ':')).encode(),
                                         method='POST', headers={
                                             'Authorization': 'Bearer ' + self._token,
                                             'Content-Type': 'application/json',
                                             'X-Malbut-Device-Id': self._device_id})
        try:
            with self._opener.open(request, timeout=self._timeout) as response:
                raw = response.read(8193)
                if response.status != 200 or len(raw) > 8192:
                    raise ServiceKeySyncError('invalid_ack')
                result = json.loads(raw)
        except urllib.error.HTTPError as error:
            code = error.code
            error.close()
            raise ServiceKeySyncError(
                f'http_{code}' if code in {400, 401, 403, 404, 429, 503} else 'upload_failed',
            ) from None
        except ServiceKeySyncError:
            raise
        except Exception:
            raise ServiceKeySyncError() from None
        if not isinstance(result, dict) or set(result) != set(SERVICES):
            raise ServiceKeySyncError('invalid_ack')
        reply = {}
        for name in SERVICES:
            item = result[name]
            if (not isinstance(item, dict) or set(item) != {'keyVersion', 'changed', 'apiKey'}
                    or type(item['keyVersion']) is not int or item['keyVersion'] < 0
                    or type(item['changed']) is not bool
                    or not (item['apiKey'] is None or valid_key(item['apiKey']))
                    or (item['apiKey'] is not None and not item['changed'])):
                raise ServiceKeySyncError('invalid_ack')
            reply[name] = (item['keyVersion'], item['changed'], item['apiKey'])
        return reply
