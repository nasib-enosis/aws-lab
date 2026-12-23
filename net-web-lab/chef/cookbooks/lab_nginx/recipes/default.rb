package 'nginx'

template '/usr/share/nginx/html/index.html' do
  source 'index.html.erb'
  mode '0644'
  variables(cookbook_version: run_context.cookbook_collection['lab_nginx'].version)
end

template '/etc/nginx/nginx.conf' do
  source 'nginx.conf.erb'
  mode '0644'
  verify 'nginx -t -c %{path}'
  notifies :reload, 'service[nginx]'
end

service 'nginx' do
  action [:enable, :start]
end
