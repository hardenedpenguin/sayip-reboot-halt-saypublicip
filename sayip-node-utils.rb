#!/usr/bin/env ruby
# frozen_string_literal: true

#
# sayip-node-utils - Unified Ruby script for SayIP functionality
# Handles local IP, public IP, halt, and reboot
# Copyright (c) 2025-2026 Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
#

utils_path = if File.exist?(File.expand_path('lib/sayip/utils.rb', __dir__))
               File.expand_path('lib/sayip/utils.rb', __dir__)
             else
               '/usr/lib/sayip-node-utils/utils.rb'
             end
require utils_path

def take_cli_args!
  force = false
  node = nil
  ARGV.dup.each do |arg|
    ARGV.shift
    if arg == '--force'
      force = true
    elsif node.nil?
      node = arg
    end
  end
  [node, force]
end

def print_usage(program_name)
  $stderr.puts "Usage: #{program_name} <action> [arguments]"
  $stderr.puts ''
  $stderr.puts 'Actions (long form):'
  $stderr.puts '  local [node]            - Announce local IP addresses'
  $stderr.puts '  public [node]           - Announce public IP address'
  $stderr.puts '  halt [node] [--force]   - Halt the system (with audio notification)'
  $stderr.puts '  reboot [node] [--force] - Reboot the system (with audio notification)'
  $stderr.puts ''
  $stderr.puts 'Actions (short form):'
  $stderr.puts '  l [node]                - Announce local IP addresses'
  $stderr.puts '  p [node]                - Announce public IP address'
  $stderr.puts '  h [node] [--force]      - Halt the system (with audio notification)'
  $stderr.puts '  r [node] [--force]      - Reboot the system (with audio notification)'
  $stderr.puts ''
  $stderr.puts 'If node is omitted, NODE from /etc/default/sayip is used, or every local node.'
  $stderr.puts 'Use --force to halt/reboot without a valid node number (no audio).'
end

def resolve_nodes!(utils, explicit, program_name, action)
  nodes = utils.announce_nodes(explicit)
  return nodes unless nodes.empty?

  $stderr.puts "No valid node number supplied - usage: #{program_name} #{action} [node]"
  $stderr.puts 'Set NODE in /etc/default/sayip or pass a node number.'
  exit 1
end

def announce_on_nodes(nodes)
  failed = false
  nodes.each do |node|
    failed = true unless yield node
  end
  exit 1 if failed
end

def main
  program_name = File.basename($PROGRAM_NAME)
  utils = SayIP::Utils.default
  action = ARGV.shift

  action_map = {
    'l' => 'local',
    'p' => 'public',
    'h' => 'halt',
    'r' => 'reboot'
  }

  action = action_map[action] if action && action.length == 1

  case action
  when 'local'
    node, _force = take_cli_args!
    nodes = resolve_nodes!(utils, node, program_name, 'local')
    announce_on_nodes(nodes) { |n| utils.say_local_ip(n, program_name: program_name) }
  when 'public'
    node, _force = take_cli_args!
    nodes = resolve_nodes!(utils, node, program_name, 'public')
    announce_on_nodes(nodes) { |n| utils.say_public_ip(n, program_name: program_name) }
  when 'halt'
    node, force = take_cli_args!
    nodes = utils.announce_nodes(node)
    utils.halt_system(nodes, force: force, program_name: program_name)
  when 'reboot'
    node, force = take_cli_args!
    nodes = utils.announce_nodes(node)
    utils.reboot_system(nodes, force: force, program_name: program_name)
  else
    print_usage(program_name)
    exit 1
  end
end

main if __FILE__ == $PROGRAM_NAME
