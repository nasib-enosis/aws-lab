# The instance bootstrap overrides the three lab values with a JSON file (cinc-client -j).
default['lab']['policy_version'] = 'unknown'
default['lab']['instance_id'] = 'unknown'
default['lab']['az'] = 'unknown'

default['lab_nginx']['backend'] = 'http://data.lab.internal'
default['lab_nginx']['resolver'] = '169.254.169.253'
