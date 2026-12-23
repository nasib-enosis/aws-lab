# Policy for the nginx (front) servers.
name 'nginx'

run_list 'lab_nginx::default'

cookbook 'lab_nginx', path: '../cookbooks/lab_nginx'
