# Attributes: settings with default values. The Policyfile (or a recipe) can override them.
# Read them in recipes and templates as node['web']['message'].
default['web']['message'] = 'Hello from the web cookbook'

# Shown on the page and in /api/info. Bump it in the Policyfile with every change you push,
# so you can see which config a server is running.
default['web']['version'] = '0'

# Apache's port. It listens on 127.0.0.1 only: Nginx (port 80) is the only way in.
default['web']['apache_port'] = 8080

# Nginx rules, kept as data: the Nginx template loops over these lists.
# Old path => new path, answered with 301 (moved permanently).
default['web']['redirects'] = {}
# Paths that no longer exist on purpose, answered with 410 (gone).
default['web']['gone'] = []
