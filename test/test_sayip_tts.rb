# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/sayip/utils'

class SayIPTTSTest < Minitest::Test
  def setup
    @utils = SayIP::Utils.new(playback_padding: 0.0)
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
      utils = SayIP::Utils.new(tts_binary: fake_asl_tts(dir), playback_padding: 0.0, busy_check: false)
      played = nil
      play = lambda do |_node, path|
        played = path
        File.exist?("#{path}.ul")
      end

      utils.stub(:play_audio, play) do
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

  private

  # Writes 0.1s of silence to the -f base path, like asl-tts does.
  def fake_asl_tts(dir)
    path = File.join(dir, 'asl-tts')
    File.write(path, <<~SH)
      #!/bin/sh
      while [ $# -gt 0 ]; do [ "$1" = -f ] && out="$2"; shift; done
      head -c 800 /dev/zero > "$out.ul"
    SH
    File.chmod(0o755, path)
    path
  end
end
