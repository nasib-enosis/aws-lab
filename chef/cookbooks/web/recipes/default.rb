#
# Cookbook:: web
# Recipe:: default
#
# Each block below is a resource: a desired state, not a command. Cinc checks the
# machine first and only acts when it differs, so running this again changes nothing.

# Apache must be installed (uses dnf on Amazon Linux).
package 'httpd'

# Apache must start at boot (enable) and be running now (start).
service 'httpd' do
  action [:enable, :start]
end

# The page must have exactly this content. Cinc renders the template with the
# variables below and rewrites the file only if the result differs.
# node[...] values come from Ohai (facts Cinc gathers about the machine at each run)
# and from attributes.
template '/var/www/html/index.html' do
  source 'index.html.erb'
  mode '0644'
  variables(
    message: node['web']['message'],
    instance_id: node['ec2'] ? node['ec2']['instance_id'] : 'unknown',
    az: node['ec2'] ? node['ec2']['placement_availability_zone'] : 'unknown'
  )
end
