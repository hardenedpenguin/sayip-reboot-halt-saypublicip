# frozen_string_literal: true

#
# Core SayIP logic for AllStarLink nodes.
# Copyright (c) 2025-2026 Jory A. Pratt, W5GLE <geekypenguin@gmail.com>
#

require 'ipaddr'
require 'net/http'
require 'socket'
require 'tmpdir'
require 'uri'

module SayIP
  class Utils
    HALT_TEXT = 'The node is shutting down.'
    REBOOT_TEXT = 'The node is rebooting.'

    IP_URLS = [
      'https://api.ipify.org',
      'https://ifconfig.me'
    ].freeze

    SPOKEN_CHARS = {
      '0' => 'zero', '1' => 'one', '2' => 'two', '3' => 'three', '4' => 'four',
      '5' => 'five', '6' => 'six', '7' => 'seven', '8' => 'eight', '9' => 'nine',
      '.' => 'dot'
    }.freeze

    DEFAULT_SKIP_PREFIXES = %w[lo docker veth br-].freeze
    ULAW_BYTES_PER_SEC = 8000.0
    CONFIG_PATH = '/etc/default/sayip'
    # Piper needs a few seconds per phrase, longer on a Raspberry Pi.
    TTS_TIMEOUT = 120.0

    DEFAULT_CONFIG = {
      node: nil,
      tts_binary: '/usr/bin/asl-tts',
      tts_voice: '',
      tts_speed: '',
      playback_padding: 0.5,
      skip_if_prefix: DEFAULT_SKIP_PREFIXES,
      local_ip_mode: 'default_route',
      local_ip_interface: '',
      prefer_interfaces: [],
      user_agent: 'sayip-node-utils/1.0',
      busy_check: true,
      busy_wait_max: 120.0,
      busy_poll_interval: 0.5
    }.freeze

    # Only RX keyed means someone is talking into the node. Do not treat
    # RPT_TXKEYED/ETXKEYED as busy: hangtime and linked remote traffic keep TX
    # up and would block *A1/*A3 forever on a connected node.
    XNODE_BUSY_KEYS = %w[RPT_RXKEYED XX_RPT_RXKEYED].freeze
    MIN_BUSY_POLL_INTERVAL = 0.1

    def self.default
      @default ||= new
    end

    def initialize(overrides = {})
      @config = DEFAULT_CONFIG.merge(load_config_file).merge(overrides)
      @config[:skip_if_prefix] = parse_skip_prefixes(@config[:skip_if_prefix])
      @config[:prefer_interfaces] = parse_interface_list(@config[:prefer_interfaces])
    end

    attr_reader :config

    def validate_node(node)
      return false unless node

      node.match?(/^\d{1,10}$/)
    end

    def configured_node
      node = @config[:node].to_s.strip
      validate_node(node) ? node : nil
    end

    def parse_local_nodes(output)
      output.to_s.each_line.map(&:strip).grep(/\A\d{1,10}\z/).uniq
    end

    def local_nodes
      parse_local_nodes(asterisk_capture('rpt localnodes'))
    end

    # Explicit CLI node wins, then NODE from /etc/default/sayip, then every
    # local node. DTMF commands omit the node so sayip.conf stays node-agnostic.
    def announce_nodes(explicit = nil)
      explicit = explicit.to_s.strip
      return [explicit] if validate_node(explicit)
      return [] unless explicit.empty?

      node = configured_node
      return [node] if node

      local_nodes
    end

    def parse_ipv4(text)
      addr = IPAddr.new(text.strip)
      return text.strip if addr.ipv4?

      nil
    rescue IPAddr::InvalidAddressError
      nil
    end

    def usable_local_ipv4(text)
      parsed = parse_ipv4(text)
      return nil unless parsed

      addr = IPAddr.new(parsed)
      return nil if addr.loopback?

      parsed
    rescue IPAddr::InvalidAddressError
      nil
    end

    def asterisk_cmd(cmd)
      ok = system('asterisk', '-rx', cmd, out: File::NULL, err: File::NULL)
      warn "Warning: Asterisk command failed: #{cmd}" unless ok
      ok
    end

    def asterisk_capture(cmd)
      IO.popen(['asterisk', '-rx', cmd], err: File::NULL, &:read)
    rescue StandardError => e
      warn "Warning: Asterisk command failed: #{cmd}: #{e.message}"
      ''
    end

    def node_channel_busy?(node)
      query_channel_status(node) == :busy
    end

    def ensure_channel_idle(node)
      return true unless busy_check_enabled?

      max_wait = @config[:busy_wait_max]
      interval = busy_poll_interval
      waited = 0.0
      warned_busy = false
      warned_unknown = false

      loop do
        status = query_channel_status(node)

        case status
        when :idle
          return true
        when :busy
          unless warned_busy
            warn "Warning: Node #{node} channel busy; waiting up to #{max_wait}s for idle"
            warned_busy = true
          end
        when :unknown
          unless warned_unknown
            warn "Warning: Could not query node #{node} channel status; waiting for Asterisk"
            warned_unknown = true
          end
        end

        if max_wait <= 0
          warn channel_skip_message(node, status)
          return false
        end

        if waited >= max_wait
          warn "Warning: Node #{node} channel not ready after #{max_wait}s; skipping IP announcement"
          return false
        end

        sleep(interval)
        waited += interval
      end
    end

    def play_audio(node, audio_path)
      unless asterisk_cmd("rpt localplay #{node} #{audio_path}")
        warn "Warning: Failed to play audio #{audio_path} on node #{node}"
        return false
      end
      true
    end

    def get_local_ips
      select_configured_local_ips.uniq
    rescue StandardError => e
      warn "Warning: Error getting local IPs: #{e.message}"
      []
    end

    def get_public_ip
      IP_URLS.each do |url|
        ip = fetch_ip_from(url)
        return ip if ip
      end
      nil
    end

    def say_local_ip(node, program_name: $PROGRAM_NAME)
      unless validate_node(node)
        $stderr.puts "No valid node number supplied - usage: #{program_name} local [node]"
        return false
      end

      ips = get_local_ips
      if ips.empty?
        warn 'Warning: No local IP addresses found'
        return false
      end

      text = ips.map { |ip| "Local I P address #{spell_ip(ip)}." }.join(' ')
      speak(node, text, wait_for_idle: true)
    end

    def say_public_ip(node, program_name: $PROGRAM_NAME)
      unless validate_node(node)
        $stderr.puts "Usage: #{program_name} public [node]"
        return false
      end

      ip = get_public_ip
      unless ip
        $stderr.puts 'Failed to retrieve a valid public IP address from all sources'
        return false
      end

      speak(node, "Public I P address #{spell_ip(ip)}.", wait_for_idle: true)
    end

    def halt_system(nodes, force: false, program_name: $PROGRAM_NAME)
      nodes = Array(nodes).select { |node| validate_node(node) }
      if nodes.empty? && !force
        $stderr.puts "Usage: #{program_name} halt [node]  (or #{program_name} halt --force)"
        exit 1
      end

      nodes.each { |node| speak(node, HALT_TEXT) }

      run_shutdown(:halt)
    end

    def reboot_system(nodes, force: false, program_name: $PROGRAM_NAME)
      nodes = Array(nodes).select { |node| validate_node(node) }
      if nodes.empty? && !force
        $stderr.puts "Usage: #{program_name} reboot [node]  (or #{program_name} reboot --force)"
        exit 1
      end

      nodes.each { |node| speak(node, REBOOT_TEXT) }

      run_shutdown(:reboot)
    end

    # "10.8.0.9" -> "one zero dot eight dot zero dot nine"
    def spell_ip(address)
      address.each_char.map { |ch| SPOKEN_CHARS.fetch(ch) }.join(' ')
    end

    # Render text with asl-tts and play it on the node. With wait_for_idle,
    # the busy check runs after rendering so Piper's delay cannot let the
    # channel turn busy between the check and playback.
    def speak(node, text, wait_for_idle: false)
      Dir.mktmpdir('sayip-tts-') do |dir|
        # Asterisk must read the audio even when the renderer ran as root.
        File.chmod(0o755, dir)
        base = File.join(dir, 'msg')
        return false unless render_tts(node, text, base)

        ulaw = "#{base}.ul"
        File.chmod(0o644, ulaw)
        return false if wait_for_idle && !ensure_channel_idle(node)
        return false unless play_audio(node, base)

        sleep(ulaw_duration(ulaw))
        true
      end
    end

    def tts_argv(node, text, base)
      argv = [@config[:tts_binary], '-n', node.to_s, '-t', text]
      voice = @config[:tts_voice].to_s.strip
      argv += ['-v', voice] unless voice.empty?
      speed = @config[:tts_speed].to_s.strip
      unless speed.empty?
        if !speed.match?(/\A\d+(\.\d+)?\z/) || speed.to_f <= 0
          warn "Warning: Invalid TTS_SPEED #{speed.inspect}; using the voice's default speed"
        elsif tts_supports_length_scale?
          argv += ['-l', speed]
        else
          warn 'Warning: This asl-tts does not support -l (needs asl3-tts 3.0+); ignoring TTS_SPEED'
        end
      end
      argv + ['-f', base]
    end

    private

    def load_config_file
      return {} unless File.readable?(CONFIG_PATH)

      config = {}
      File.readlines(CONFIG_PATH, chomp: true).each do |line|
        line = line.strip
        next if line.empty? || line.start_with?('#')

        key, value = line.split('=', 2)
        next unless key && value

        apply_config_setting(config, key.strip, value.strip)
      end
      config
    rescue StandardError => e
      warn "Warning: Could not read #{CONFIG_PATH}: #{e.message}"
      {}
    end

    def apply_config_setting(config, key, value)
      case key
      when 'NODE'
        config[:node] = value
      when 'TTS_VOICE'
        config[:tts_voice] = value
      when 'TTS_SPEED'
        config[:tts_speed] = value
      when 'PLAYBACK_PADDING'
        config[:playback_padding] = value.to_f
      when 'SKIP_IF_PREFIX'
        config[:skip_if_prefix] = value
      when 'LOCAL_IP_MODE'
        config[:local_ip_mode] = value.downcase
      when 'LOCAL_IP_INTERFACE'
        config[:local_ip_interface] = value
      when 'PREFER_INTERFACES'
        config[:prefer_interfaces] = value
      when 'PREFER_DEFAULT_ROUTE'
        # Legacy setting: "no" meant announce all interfaces in older releases.
        config[:local_ip_mode] = 'all' unless %w[yes true 1].include?(value.downcase)
      when 'USER_AGENT'
        config[:user_agent] = value
      when 'BUSY_CHECK'
        config[:busy_check] = truthy?(value)
      when 'BUSY_WAIT_MAX'
        config[:busy_wait_max] = value.to_f
      when 'BUSY_POLL_INTERVAL'
        config[:busy_poll_interval] = value.to_f
      end
    end

    def truthy?(value)
      %w[1 yes true on].include?(value.downcase)
    end

    def busy_check_enabled?
      @config[:busy_check]
    end

    def busy_poll_interval
      [@config[:busy_poll_interval].to_f, MIN_BUSY_POLL_INTERVAL].max
    end

    def query_channel_status(node)
      xnode = asterisk_capture("rpt xnode #{node}")
      return :unknown if xnode.empty?

      return :busy if xnode_busy?(xnode)

      stats = asterisk_capture("rpt stats #{node}")
      return :busy if stats_busy?(stats)

      :idle
    end

    def channel_skip_message(node, status)
      case status
      when :unknown
        "Warning: Could not query node #{node} channel status; skipping IP announcement"
      else
        "Warning: Node #{node} channel busy; skipping IP announcement"
      end
    end

    def xnode_busy?(output)
      XNODE_BUSY_KEYS.any? { |key| xnode_keyed?(output, key) }
    end

    def xnode_keyed?(output, key)
      match = output.match(/^#{Regexp.escape(key)}=(\d+)/)
      match && match[1] == '1'
    end

    def stats_busy?(output)
      return false if output.empty?

      return true if output.match?(/Signal on input\.+: YES/)
      # Only "QUEUED IN TAIL" means an ID will transmit shortly.
      # "QUEUED FOR CLEANUP" is a normal idle-ish state on ASL3 and must not block.
      return true if output.match?(/Identifier state\.+: QUEUED IN TAIL/)

      false
    end

    def parse_skip_prefixes(value)
      case value
      when Array
        value
      when String
        value.split(',').map(&:strip).reject(&:empty?)
      else
        DEFAULT_SKIP_PREFIXES.dup
      end
    end

    def skipped_interface?(name)
      @config[:skip_if_prefix].any? { |prefix| name.start_with?(prefix) }
    end

    def parse_interface_list(value)
      case value
      when Array
        value.map(&:to_s).map(&:strip).reject(&:empty?)
      when String
        value.split(',').map(&:strip).reject(&:empty?)
      else
        []
      end
    end

    def local_ip_mode
      mode = @config[:local_ip_mode].to_s.downcase
      mode == 'all' ? 'all' : 'default_route'
    end

    def select_configured_local_ips
      iface = @config[:local_ip_interface].to_s.strip
      return ip_on_named_interface(iface) unless iface.empty?

      @config[:prefer_interfaces].each do |preferred|
        ip = ip_on_interface(preferred)
        return [ip] if ip
      end

      case local_ip_mode
      when 'all'
        select_all_local_ips
      else
        select_default_route_ip
      end
    end

    def ip_on_named_interface(iface)
      ip = ip_on_interface(iface)
      unless ip
        warn "Warning: No IPv4 address on configured interface #{iface}"
        return []
      end

      [ip]
    end

    def select_default_route_ip
      iface = default_route_iface
      unless iface
        warn 'Warning: No default IPv4 route found; falling back to primary interface'
        return select_all_local_ips.take(1)
      end

      ip = ip_on_interface(iface)
      unless ip
        warn "Warning: No IPv4 address on default-route interface #{iface}; falling back to primary interface"
        return select_all_local_ips.take(1)
      end

      [ip]
    end

    def select_all_local_ips
      pairs = collect_ips_from_ifaddrs
      pairs = collect_ips_from_ip_addr if pairs.empty?
      pairs.map(&:first)
    end

    def ip_on_interface(iface)
      pairs = collect_ips_from_ifaddrs(skip_filtered: false)
      pairs = collect_ips_from_ip_addr(skip_filtered: false) if pairs.empty?

      match = pairs.find { |(_, name)| name == iface }
      match&.first
    end

    def default_route_iface
      IO.popen(%w[ip -4 route show default], err: File::NULL) do |io|
        io.each_line do |line|
          return Regexp.last_match(1) if line =~ /\bdev\s+(\S+)/
        end
      end
      nil
    rescue StandardError
      nil
    end

    def collect_ips_from_ifaddrs(skip_filtered: true)
      return [] unless Socket.respond_to?(:getifaddrs)

      pairs = []
      Socket.getifaddrs.each do |ifaddr|
        next if skip_filtered && skipped_interface?(ifaddr.name)
        next unless ifaddr.addr&.ipv4?

        ip = ifaddr.addr.ip_address
        parsed = usable_local_ipv4(ip)
        pairs << [parsed, ifaddr.name] if parsed
      end
      pairs
    end

    def collect_ips_from_ip_addr(skip_filtered: true)
      pairs = []
      current_iface = nil

      IO.popen(%w[ip addr show], err: File::NULL) do |io|
        io.each_line do |line|
          if line =~ /^\d+:\s+([^:@]+)/
            current_iface = Regexp.last_match(1)
          elsif line =~ %r{inet\s+(\d{1,3}(?:\.\d{1,3}){3})/}
            ip = Regexp.last_match(1)
            next if current_iface.nil? || (skip_filtered && skipped_interface?(current_iface))

            parsed = usable_local_ipv4(ip)
            pairs << [parsed, current_iface] if parsed
          end
        end
      end

      pairs
    end

    def fetch_ip_from(url)
      uri = URI(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = (uri.scheme == 'https')
      http.read_timeout = 10
      http.open_timeout = 5

      request = Net::HTTP::Get.new(uri)
      request['User-Agent'] = @config[:user_agent]

      response = http.request(request)
      return nil unless response.is_a?(Net::HTTPSuccess)

      parse_ipv4(response.body)
    rescue StandardError => e
      warn "IP service #{url} failed: #{e.message}"
      nil
    end

    def ulaw_duration(path)
      size = File.size?(path) || 0
      (size / ULAW_BYTES_PER_SEC) + @config[:playback_padding]
    end

    def render_tts(node, text, base)
      binary = @config[:tts_binary]
      unless File.executable?(binary)
        warn "Warning: #{binary} not found; install the asl3-tts package"
        return false
      end

      log = "#{base}.log"
      # asl-tts warns and falls back to / when started from an unreadable cwd.
      pid = Process.spawn(*tts_argv(node, text, base),
                          chdir: File.dirname(base), in: File::NULL, out: File::NULL, err: log)
      status = wait_with_timeout(pid, TTS_TIMEOUT)
      unless status&.success?
        reason = status ? File.read(log).lines.last.to_s.strip : "timed out after #{TTS_TIMEOUT.to_i}s"
        warn "Warning: asl-tts failed: #{reason.empty? ? 'no output' : reason}"
        return false
      end

      return true if File.size?("#{base}.ul")

      warn 'Warning: asl-tts did not produce any audio'
      false
    end

    def wait_with_timeout(pid, timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        _, status = Process.waitpid2(pid, Process::WNOHANG)
        return status if status

        if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          Process.kill('KILL', pid)
          Process.waitpid(pid)
          return nil
        end
        sleep(0.1)
      end
    end

    # asl3-tts 3.0+ documents -l (length scale); older releases reject unknown flags.
    def tts_supports_length_scale?
      help = IO.popen([@config[:tts_binary], '-h'], err: %i[child out], &:read).to_s.downcase
      help.include?('-l ') || help.include?('length_scale')
    rescue StandardError
      false
    end

    def run_shutdown(kind)
      cmd = kind == :halt ? '/usr/sbin/poweroff' : '/usr/sbin/reboot'

      if Process.euid.zero?
        exec(cmd)
      else
        exec('sudo', '-n', cmd)
      end

      # exec only returns on failure
      $stderr.puts "Failed to run #{cmd} (are you root or configured in sudoers?)"
      exit 1
    end
  end
end
