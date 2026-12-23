# Policy for the Elastic IP failover: the server that runs it takes the address.
name 'eip_demo'

run_list 'lab_eip::default'

cookbook 'lab_eip', path: '../cookbooks/lab_eip'
