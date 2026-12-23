# Policyfile: says WHAT a machine runs. "cinc install" resolves it into web.lock.json,
# which pins the exact cookbook versions, so every instance runs identical code.
# "cinc export --archive" then packs the lock file + cookbooks into one .tgz.

# The policy's name. The exported archive is named after it (web-<revision>.tgz).
name 'web'

# Where cookbooks not listed below with a path would come from (the public Supermarket).
# We use none yet; it is here for when you add a community cookbook.
default_source :supermarket

# The recipes to run, in order. 'web::default' = recipes/default.rb of the web cookbook.
run_list 'web::default'

# Our own cookbook, read from this repo instead of the Supermarket.
cookbook 'web', path: '../cookbooks/web'

# Attribute values set by the policy. They override the cookbook's defaults
# (cookbooks/web/attributes/default.rb), so one cookbook can serve several policies.
default['web']['message'] = 'Nginx in front of Apache, configured by Cinc'

# Bump this with every change you push to the servers. The page and /api/info show it.
default['web']['version'] = '3'

# Nginx rules. To add one: add a line, bump the version above, run "bash lab-stack.sh apply".
# Cinc rewrites the Nginx config and reloads Nginx only; Apache is not touched.
default['web']['redirects'] = {
  '/old-page' => '/',
  '/old-api-info' => '/api/info',
  '/old-blog' => '/',
}
default['web']['gone'] = [
  '/removed-page',
]
