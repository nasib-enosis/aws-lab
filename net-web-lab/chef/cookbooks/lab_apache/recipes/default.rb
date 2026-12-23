package 'httpd'

template '/var/www/html/index.html' do
  source 'index.html.erb'
  mode '0644'
  variables(cookbook_version: run_context.cookbook_collection['lab_apache'].version)
end

file '/var/www/html/health' do
  content "ok\n"
  mode '0644'
end

file '/etc/httpd/conf.d/lab.conf' do
  content "ServerTokens Prod\nServerSignature Off\n"
  mode '0644'
  notifies :reload, 'service[httpd]'
end

service 'httpd' do
  action [:enable, :start]
end
