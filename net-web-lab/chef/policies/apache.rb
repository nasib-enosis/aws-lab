# Policy for the Apache (back) servers.
name 'apache'

run_list 'lab_apache::default'

cookbook 'lab_apache', path: '../cookbooks/lab_apache'
