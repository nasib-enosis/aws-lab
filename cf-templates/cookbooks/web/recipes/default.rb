# Does what the user data script did in layers 2 to 4.
# node['ec2'] is filled in by Ohai from the instance metadata service (IMDSv2).
# node['lab'] comes from the JSON file that user data writes.

package 'httpd'

file '/var/www/html/index.html' do
  content "<h1>#{node['lab']['stack_name']}</h1>" \
          "<p>Instance: #{node['ec2']['instance_id']}</p>" \
          "<p>AZ: #{node['ec2']['placement_availability_zone']}</p>" \
          "<p>Configured by Chef</p>\n"
  mode '0644'
end

service 'httpd' do
  action [:enable, :start]
end
