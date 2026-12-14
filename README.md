# aws-lab
Testing AWS with CloudFormation

## Web tier lab

A small web app built in layers. Each template in [cf-templates](cf-templates) contains everything in the one before it.

| Layer | Template | Adds |
|---|---|---|
| 1 | `web-tier.yaml` | Security groups |
| 2 | `web-tier-l2.yaml` | IAM role, launch template, Auto Scaling group, CPU scaling policy |
| 3 | `web-tier-l3.yaml` | Application Load Balancer and health checks |
| 4 | `web-tier-l4.yaml` | CloudWatch alarms, SNS topic, dashboard |
| 5 | `web-tier-l5.yaml` | Server setup with Chef instead of a shell script |

Run the helper from `cf-templates`:

```bash
bash lab-stack.sh up 5       # deploy or update to a layer (1 to 5)
bash lab-stack.sh down 4     # roll back to a lower layer
bash lab-stack.sh status     # show the stack and its resources
bash lab-stack.sh destroy    # delete the stack and the cookbook bucket
```

The load balancer and instances are billed while they run.

## Chef (layer 5)

Chef configures a server from a description of the state you want ("this package is installed, this service is running"). The lab uses [Cinc](https://cinc.sh), the free community build of Chef, in **local mode**: there is no Chef server, and each instance configures itself.

### Terms

| Term | Meaning | Here |
|---|---|---|
| Resource | One thing to manage | `package`, `file`, `service` |
| Recipe | A list of resources, applied in order | `recipes/default.rb` |
| Cookbook | A folder of recipes and their metadata | `cf-templates/cookbooks/web` |
| Run list | Which recipes to apply | `recipe[web]` |
| Attributes | Data a recipe can read | Stack name, instance ID, AZ |

### Flow

On your machine, `bash lab-stack.sh up 5`:

1. Calculates a version number from the contents of `cookbooks/`.
2. Creates the S3 bucket if it does not exist.
3. Packs the cookbook and uploads it as `web/<version>.tar.gz`.
4. Deploys the template, passing the bucket name and version.

On each new instance, the user data script:

1. Installs the CloudFormation signal tool and Cinc.
2. Downloads and unpacks the cookbook from S3.
3. Writes the stack name to `attributes.json`.
4. Runs `cinc-client --local-mode`, which gathers facts about the machine, reads the recipe and applies each resource.
5. Checks that the web page responds.
6. Signals success or failure to CloudFormation.

### Changing the server setup

Edit `cookbooks/web/recipes/default.rb` and run `bash lab-stack.sh up 5` again. The new version number makes CloudFormation replace the instances one at a time. A failed signal should roll the update back.

Running instances do not pick up cookbook changes by themselves, because Chef runs only at first boot.

### Troubleshooting

Open a Session Manager shell on the instance and read `/var/log/cloud-init-output.log`.
