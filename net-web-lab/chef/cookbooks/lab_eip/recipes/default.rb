instance = node['lab']['instance_id']
allocation = node['lab_eip']['allocation_id']
region = node['lab_eip']['region']

raise 'instance_id, allocation_id and region are all required' unless instance && allocation && region

# Does nothing if this server already holds the address.
execute 'take over the Elastic IP' do
  command ['aws', 'ec2', 'associate-address', '--region', region,
           '--allocation-id', allocation, '--instance-id', instance, '--allow-reassociation']
  not_if do
    shell_out!('aws', 'ec2', 'describe-addresses', '--region', region, '--allocation-ids', allocation,
               '--query', 'Addresses[0].InstanceId', '--output', 'text').stdout.strip == instance
  end
end
