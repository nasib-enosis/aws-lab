#
# Cookbook:: web
# Recipe:: apache
#
# Copyright:: 2026, The Authors, All Rights Reserved.
#
# Apache is the "app": it serves the home page and /api/info, on 127.0.0.1:8080 only.
# Each block below is a resource: a desired state, not a command. Cinc checks the
# machine first and only acts when it differs, so running this again changes nothing.

# Apache must be installed (uses dnf on Amazon Linux).
package 'httpd'

# The httpd.conf that comes with the package has "Listen 80", which would clash with Nginx,
# and an access log format without the request ID. This resource keeps the rest of that file
# as it is and only comments out those two lines (conf.d/web.conf replaces them).
# lazy = read the file when this resource runs (after the package is installed), not
# when Cinc loads the recipe. If the lines are already gone, the content is unchanged and
# Cinc does nothing.
file '/etc/httpd/conf/httpd.conf' do
  content(lazy do
    ::File.read('/etc/httpd/conf/httpd.conf')
          .sub(/^Listen 80$/, '# Listen 80 removed by Cinc: see conf.d/web.conf')
          .sub(/^(\s*)CustomLog "logs\/access_log" combined$/, '\1# CustomLog removed by Cinc: see conf.d/web.conf')
  end)
  notifies :restart, 'service[httpd]'
end

# Our own Apache settings, in a file of their own: the port, and how the pages are served.
# A port change needs a restart (a reload can't move Apache to another port).
template '/etc/httpd/conf.d/web.conf' do
  source 'apache-web.conf.erb'
  mode '0644'
  variables(port: node['web']['apache_port'])
  notifies :restart, 'service[httpd]'
end

# Facts used by both pages. node['ec2'] comes from Ohai (facts Cinc gathers at each run).
page_vars = {
  message: node['web']['message'],
  version: node['web']['version'],
  instance_id: node['ec2'] ? node['ec2']['instance_id'] : 'unknown',
  az: node['ec2'] ? node['ec2']['placement_availability_zone'] : 'unknown',
}

# The home page. Cinc renders the template and rewrites the file only if the result differs.
template '/var/www/html/index.html' do
  source 'index.html.erb'
  mode '0644'
  variables(page_vars)
end

# /api/info: a small JSON file. Apache is told in web.conf to send it as application/json.
directory '/var/www/html/api'

template '/var/www/html/api/info' do
  source 'api-info.json.erb'
  mode '0644'
  variables(page_vars)
end

# Apache must start at boot (enable) and be running now (start).
service 'httpd' do
  action [:enable, :start]
end
