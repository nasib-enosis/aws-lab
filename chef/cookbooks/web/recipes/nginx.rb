#
# Cookbook:: web
# Recipe:: nginx
#
# Copyright:: 2026, The Authors, All Rights Reserved.
#
# Nginx sits in front of Apache: it takes every request on port 80 and passes it on
# to Apache on 127.0.0.1:8080.

package 'nginx'

instance_id = node['ec2'] ? node['ec2']['instance_id'] : 'unknown'

# Where Nginx keeps its short cache of Apache's answers. Nginx runs as the nginx user.
directory '/var/cache/nginx' do
  owner 'nginx'
  mode '0700'
end

# Files Nginx serves itself, without asking Apache.
directory '/usr/share/nginx/web/static' do
  recursive true
end

template '/usr/share/nginx/web/robots.txt' do
  source 'robots.txt.erb'
  mode '0644'
end

template '/usr/share/nginx/web/maintenance.html' do
  source 'maintenance.html.erb'
  mode '0644'
  variables(instance_id: instance_id)
end

# cookbook_file copies a file from the cookbook's files/ folder as it is (no template).
cookbook_file '/usr/share/nginx/web/static/style.css' do
  source 'style.css'
  mode '0644'
end

# Cinc owns the whole nginx.conf, so the file on the server is always exactly the template.
# The redirect and gone lists come from the Policyfile; the template loops over them.
template '/etc/nginx/nginx.conf' do
  source 'nginx.conf.erb'
  mode '0644'
  variables(
    apache_port: node['web']['apache_port'],
    redirects: node['web']['redirects'],
    gone: node['web']['gone']
  )
  # Before replacing the file, Cinc writes the new version to a temporary file and runs
  # this test on it (%{path} = that temporary file). If the test fails, Cinc stops with
  # an error and the old config stays in place and keeps running.
  verify 'nginx -t -c %{path}'
  # A reload makes Nginx read the new config without dropping connections.
  notifies :reload, 'service[nginx]'
end

service 'nginx' do
  action [:enable, :start]
end
