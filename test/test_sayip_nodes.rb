# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/sayip/utils'

class SayIPNodesTest < Minitest::Test
  def test_announce_nodes_prefers_explicit_then_config_then_local
    utils = SayIP::Utils.new(node: '546052')
    assert_equal ['1999'], utils.announce_nodes('1999')
    assert_equal ['546052'], utils.announce_nodes(nil)
    assert_equal [], utils.announce_nodes('abc')

    utils = SayIP::Utils.new(node: '')
    utils.stub(:local_nodes, %w[546052 546056]) do
      assert_equal %w[546052 546056], utils.announce_nodes(nil)
    end
  end

  def test_parse_local_nodes_keeps_numeric_ids
    utils = SayIP::Utils.new
    output = "Node\n----\n546052\n546056\n"
    assert_equal %w[546052 546056], utils.parse_local_nodes(output)
  end

  def test_configured_node_rejects_empty_or_invalid
    assert_equal '546052', SayIP::Utils.new(node: '546052').configured_node
    assert_nil SayIP::Utils.new(node: '').configured_node
    assert_nil SayIP::Utils.new(node: 'abc').configured_node
  end
end
