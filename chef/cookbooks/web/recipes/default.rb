#
# Cookbook:: web
# Recipe:: default
#
# The run list points here. It only pulls in the other recipes, in this order:
# Apache first (it must give up port 80), then Nginx (which takes port 80).
# include_recipe runs a recipe once, even if several places include it.

include_recipe 'web::apache'
include_recipe 'web::nginx'
