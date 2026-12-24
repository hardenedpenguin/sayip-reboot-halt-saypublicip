# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/sayip/utils'

class SayIPUtilsTest < Minitest::Test
  def setup
    @utils = SayIP::Utils.new(
      skip_if_prefix: %w[docker veth br-],
      local_ip_mode: 'all',
      playback_padding: 0.0
    )
  end

  def test_validate_node_accepts_valid_numbers
    assert @utils.validate_node('1')
    assert @utils.validate_node('12345')
    assert @utils.validate_node('1234567890')
  end

  def test_validate_node_rejects_invalid_numbers
    refute @utils.validate_node(nil)
    refute @utils.validate_node('')
    refute @utils.validate_node('12345678901')
    refute @utils.validate_node('12ab')
    refute @utils.validate_node('-1')
  end

  def test_parse_ipv4_accepts_valid_ipv4
    assert_equal '192.168.0.10', @utils.parse_ipv4('192.168.0.10')
    assert_equal '10.0.0.1', @utils.parse_ipv4(" 10.0.0.1 \n")
  end

  def test_parse_ipv4_rejects_invalid_or_non_ipv4
    assert_nil @utils.parse_ipv4('999.999.999.999')
    assert_nil @utils.parse_ipv4('not-an-ip')
    assert_nil @utils.parse_ipv4('::1')
  end

  def test_usable_local_ipv4_rejects_loopback
    assert_nil @utils.usable_local_ipv4('127.0.0.1')
    assert_equal '10.8.0.9', @utils.usable_local_ipv4('10.8.0.9')
  end

  def test_get_local_ips_default_route_mode_announces_only_route_interface
    utils = SayIP::Utils.new(local_ip_mode: 'default_route')

    utils.stub(:default_route_iface, 'wrinkles') do
      utils.stub(:collect_ips_from_ifaddrs, lambda { |**_kwargs|
        [['10.8.0.9', 'wrinkles'], ['192.168.1.50', 'wlan0']]
      }) do
        assert_equal ['10.8.0.9'], utils.get_local_ips
      end
    end
  end

  def test_get_local_ips_prefer_interfaces_before_default_route
    utils = SayIP::Utils.new(
      local_ip_mode: 'default_route',
      prefer_interfaces: ['wrinkles']
    )

    utils.stub(:default_route_iface, 'wlan0') do
      utils.stub(:collect_ips_from_ifaddrs, lambda { |**_kwargs|
        [['10.8.0.9', 'wrinkles'], ['10.10.2.50', 'wlan0']]
      }) do
        assert_equal ['10.8.0.9'], utils.get_local_ips
      end
    end
  end

  def test_get_local_ips_local_ip_interface_overrides_default_route
    utils = SayIP::Utils.new(local_ip_interface: 'wrinkles')

    utils.stub(:collect_ips_from_ifaddrs, lambda { |**_kwargs|
      [['10.8.0.9', 'wrinkles'], ['10.10.2.50', 'wlan0']]
    }) do
      assert_equal ['10.8.0.9'], utils.get_local_ips
    end
  end

  def test_get_local_ips_all_mode_announces_every_usable_address
    utils = SayIP::Utils.new(local_ip_mode: 'all')

    utils.stub(:collect_ips_from_ifaddrs, lambda { |**_kwargs|
      [['10.8.0.9', 'wrinkles'], ['192.168.1.50', 'wlan0']]
    }) do
      assert_equal ['10.8.0.9', '192.168.1.50'], utils.get_local_ips
    end
  end

  def test_skipped_interface_matches_prefixes
    assert @utils.send(:skipped_interface?, 'docker0')
    assert @utils.send(:skipped_interface?, 'veth123')
    refute @utils.send(:skipped_interface?, 'eth0')
    refute @utils.send(:skipped_interface?, 'wrinkles')
  end

  def test_ulaw_duration_from_file_size
    Tempfile.create(['test', '.ulaw']) do |tmp|
      tmp.binmode
      tmp.write("\0" * 8000)
      tmp.flush
      assert_in_delta 1.0, @utils.send(:ulaw_duration, tmp.path), 0.01
    end
  end

  def test_spell_ip_reads_digits_one_at_a_time
    assert_equal 'one nine two dot one six eight dot zero dot one zero',
                 @utils.spell_ip('192.168.0.10')
  end

  def test_tts_argv_defaults
    assert_equal ['/usr/bin/asl-tts', '-n', '546052', '-t', 'Hello', '-f', '/tmp/x/msg'],
                 @utils.tts_argv('546052', 'Hello', '/tmp/x/msg')
  end

  def test_tts_argv_passes_voice_and_supported_speed
    utils = SayIP::Utils.new(tts_voice: 'en_US-amy-low.onnx', tts_speed: '1.3')

    utils.stub(:tts_supports_length_scale?, true) do
      assert_equal ['/usr/bin/asl-tts', '-n', '1', '-t', 'Hi', '-v', 'en_US-amy-low.onnx', '-l', '1.3', '-f', 'b'],
                   utils.tts_argv('1', 'Hi', 'b')
    end
  end

  def test_tts_argv_drops_speed_when_unsupported_or_invalid
    [['1.3', false], ['fast', true], ['0', true]].each do |speed, supported|
      utils = SayIP::Utils.new(tts_speed: speed)
      utils.stub(:tts_supports_length_scale?, supported) do
        _, err = capture_io { refute_includes utils.tts_argv('1', 'Hi', 'b'), '-l' }
        assert_match(/TTS_SPEED/, err)
      end
    end
  end

  def test_speak_renders_with_asl_tts_and_plays_extensionless_path
    Dir.mktmpdir do |dir|
      fake = File.join(dir, 'asl-tts')
      File.write(fake, <<~SH)
        #!/bin/sh
        while [ $# -gt 0 ]; do [ "$1" = -f ] && out="$2"; shift; done
        head -c 800 /dev/zero > "$out.ul"
      SH
      File.chmod(0o755, fake)

      utils = SayIP::Utils.new(tts_binary: fake, playback_padding: 0.0, busy_check: false)
      played = nil
      utils.stub(:play_audio, ->(_node, path) { played = path; File.exist?("#{path}.ul") }) do
        assert utils.speak('546052', 'Hello', wait_for_idle: true)
      end
      assert_match(%r{/sayip-tts-[^/]+/msg\z}, played)
      refute File.exist?(File.dirname(played)), 'rendered audio should be cleaned up'
    end
  end

  def test_speak_fails_when_asl_tts_missing
    utils = SayIP::Utils.new(tts_binary: '/nonexistent/asl-tts')
    _, err = capture_io { refute utils.speak('546052', 'Hello') }
    assert_match(/asl3-tts/, err)
  end

  def test_config_overrides_merge
    utils = SayIP::Utils.new(user_agent: 'test-agent/1.0', tts_voice: 'male')
    assert_equal 'test-agent/1.0', utils.config[:user_agent]
    assert_equal 'male', utils.config[:tts_voice]
  end
end
