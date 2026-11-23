"""Only entry point into the sealed SDK; Python flags are never interpreted."""
import os
import pathlib
import sys
import re

resources = pathlib.Path(__file__).parent
sdk = resources / 'google-cloud-sdk'
sys.path[:0] = [str(resources), str(sdk / 'lib'), str(sdk / 'lib/third_party')]

# Fail before login or command dispatch can create alternate credential files.
for arg in sys.argv[1:]:
    if arg.split('=', 1)[0] in {
        '--flags-file', '--cred-file', '--login-config', '--update-adc', '--remote-bootstrap',
        '--access-token-file', '--impersonate-service-account', '--log-http',
    } or arg in {'application-default', 'activate-service-account', 'components', 'interactive', 'init', 'alpha', 'beta', 'preview'}:
        raise SystemExit('This command or option is not supported by the gcloud Isotope: ' + arg.split('=', 1)[0])

for name in list(os.environ):
    if name.startswith(('PYTHON', 'CLOUDSDK_PYTHON', 'DYLD_')):
        del os.environ[name]
    elif name.startswith('CLOUDSDK_') and name not in {
        'CLOUDSDK_CONFIG', 'CLOUDSDK_ACTIVE_CONFIG_NAME', 'CLOUDSDK_CORE_PROJECT',
        'CLOUDSDK_CORE_ACCOUNT', 'CLOUDSDK_CORE_DISABLE_PROMPTS',
    }:
        raise SystemExit('Unsupported gcloud Isotope environment setting: ' + name)
    elif name.startswith('GOCLOUD_'):
        raise SystemExit('Unsupported gcloud Isotope parser setting: ' + name)
    elif name in {'SSLKEYLOGFILE', 'GOOGLE_APPLICATION_CREDENTIALS', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY',
                  'http_proxy', 'https_proxy', 'all_proxy', 'REQUESTS_CA_BUNDLE', 'CURL_CA_BUNDLE', 'SSL_CERT_FILE', 'SSL_CERT_DIR'}:
        raise SystemExit('Unsupported gcloud Isotope environment setting: ' + name)

# Initial command catalog. Some SDK commands execute project code or external
# tools. Extend this list only after reviewing their credential-bearing paths.
args = sys.argv[1:]
commands = {('auth', 'login'), ('auth', 'list'), ('auth', 'revoke'), ('projects', 'list')}
if args != ['--version']:
    if tuple(args[:2]) not in commands:
        raise SystemExit('Command not supported by the gcloud Isotope')
    for option in args[2:]:
        if option in {'--help', '--quiet', '--format=json'}:
            continue
        if re.fullmatch(r'--(?:account|project|billing-project)=[A-Za-z0-9@._+-]{1,240}', option):
            continue
        raise SystemExit('Option not supported by the gcloud Isotope')

os.environ['CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK'] = '1'
os.environ['CLOUDSDK_CORE_DISABLE_USAGE_REPORTING'] = 'true'
os.environ['CLOUDSDK_CORE_DISABLE_FILE_LOGGING'] = 'true'
import av_store
av_store.install()
import gcloud
gcloud.main()
