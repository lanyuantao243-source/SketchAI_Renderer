# frozen_string_literal: true

require 'base64'
require 'json'
require 'net/http'
require 'open3'
require 'openssl'
require 'fileutils'
require 'tempfile'
require 'timeout'
require 'uri'

module SketchAI
  module Providers
    # Shared HTTP helpers and response extraction for API providers.
    class BaseProvider
      attr_reader :config

      def initialize(config)
        @config = config
      end

      def configured?
        !api_key.to_s.strip.empty?
      end

      def verify_key(_api_key = nil)
        { success: configured?, message: configured? ? 'API key is configured' : 'API key is empty' }
      end

      def generate_image(prompt:, negative_prompt: nil, image_base64: nil, reference_images: [], resolution: '1K', aspect_ratio: '1:1')
        raise NotImplementedError, "#{self.class} must implement #generate_image"
      end

      def check_task_status(_task_id)
        { success: false, message: 'This provider does not support task polling', error_code: 'UNSUPPORTED' }
      end

      protected

      def api_key
        @config.api_key
      end

      def base_url
        normalize_base_url(@config.api_base_url)
      end

      def timeout
        value = @config.timeout.to_i
        value = 180 if value <= 0
        [[value, 180].max, 300].min
      end

      def model
        @config.model.to_s.strip.empty? ? default_model : @config.model
      end

      def default_model
        'default'
      end

      def options
        @config.provider_options || {}
      end

      def normalize_base_url(url)
        url.to_s.strip.sub(%r{/+\z}, '')
      end

      def join_url(root, endpoint)
        URI.join("#{normalize_base_url(root)}/", endpoint.to_s.sub(%r{\A/+}, ''))
      end

      def request_json(method, uri, body = nil, headers: {}, timeout_seconds: nil)
        @last_request_method = method.to_s.upcase
        @last_request_uri = uri.to_s
        @last_request_started_at = Time.now
        json_body = body ? JSON.generate(body) : nil
        effective_timeout = request_timeout_value(timeout_seconds)
        log_api_request(uri, json_body, timeout_seconds: effective_timeout)
        if prefer_curl_request?(uri)
          return request_json_curl(method, uri, json_body, headers: headers, timeout_seconds: effective_timeout)
        end

        attempts = request_attempts(method)
        attempts = 1 if attempts < 1
        attempts = [attempts, 5].min
        last_error = nil

        attempts.times do |index|
          response = Timeout.timeout(hard_request_timeout(effective_timeout)) do
            request_json_net_http(method, uri, json_body, headers: headers, timeout_seconds: effective_timeout)
          end
          log_api_response(response)
          return response
        rescue StandardError => e
          last_error = e
          raise unless retryable_request_error?(e)
          break if index + 1 >= attempts

          SketchAI.log("[SketchAI API] retry #{index + 1}/#{attempts - 1} after #{e.class}: #{e.message}") if defined?(SketchAI)
          sleep([index + 1, 3].min)
        end

        return request_json_curl(method, uri, json_body, headers: headers, timeout_seconds: effective_timeout) if curl_fallback?

        raise last_error
      end

      def request_json_net_http(method, uri, json_body = nil, headers: {}, timeout_seconds: nil)
        effective_timeout = request_timeout_value(timeout_seconds)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = (uri.scheme == 'https')
        http.open_timeout = [effective_timeout, 60].min
        http.read_timeout = effective_timeout
        http.write_timeout = [effective_timeout, 120].min if http.respond_to?(:write_timeout=)
        http.keep_alive_timeout = 0 if http.respond_to?(:keep_alive_timeout=)
        http.min_version = OpenSSL::SSL::TLS1_2_VERSION if http.use_ssl? && http.respond_to?(:min_version=)

        request = build_request(method, uri)
        request['Content-Type'] = 'application/json'
        request['Accept'] = 'application/json'
        request['Connection'] = 'close'
        request['User-Agent'] = "SketchAI-Renderer/#{SketchAI::PLUGIN_VERSION}"
        headers.each { |key, value| request[key] = value unless value.to_s.empty? }
        request.body = json_body if json_body

        http.request(request)
      end

      def request_attempts(method)
        return options['retry_count'].to_i if options.key?('retry_count')

        # Do not retry image-generation POSTs by default: a slow API may have
        # already accepted the task, and retrying can duplicate cost/usage.
        method.to_s.upcase == 'POST' ? 1 : 2
      end

      def hard_request_timeout(timeout_seconds = nil)
        request_timeout_value(timeout_seconds) + 20
      end

      def request_timeout_value(value = nil)
        seconds = value.to_i
        return timeout if seconds <= 0

        [[seconds, 30].max, 1_200].min
      end

      def request_json_curl(method, uri, json_body = nil, headers: {}, timeout_seconds: nil)
        effective_timeout = request_timeout_value(timeout_seconds)
        Tempfile.create(['sketchai_request', '.json']) do |request_file|
          Tempfile.create(['sketchai_curl_body', '.txt']) do |body_file|
            Tempfile.create(['sketchai_curl_headers', '.txt']) do |header_file|
              request_file.binmode
              request_file.write(json_body.to_s)
              request_file.close
              body_file.close
              header_file.close

              command = [
                curl_executable,
                '-sS',
                '-L',
                '-X', method.to_s.upcase,
                '--connect-timeout', [effective_timeout, 60].min.to_s,
                '--max-time', effective_timeout.to_s,
                '-H', 'Content-Type: application/json',
                '-H', 'Accept: application/json',
                '-H', 'Connection: close',
                '-o', body_file.path,
                '-D', header_file.path,
                '-w', '%{http_code}'
              ]
              headers.each { |key, value| command += ['-H', "#{key}: #{value}"] unless value.to_s.empty? }
              command += ['--data-binary', "@#{request_file.path}"] if json_body
              command << uri.to_s

              stdout, stderr, status = run_curl_command(command)
              body = File.exist?(body_file.path) ? File.binread(body_file.path) : ''
              headers_text = File.exist?(header_file.path) ? File.binread(header_file.path) : ''
              code = stdout.to_s.strip
              code = http_code_from_headers(headers_text) if code.empty? || code == '000'

              unless status.success?
                diagnostic = curl_diagnostic(status, stdout, stderr, body, headers_text)
                raise "curl failed. #{diagnostic}"
              end

              if code.empty? || code == '000'
                diagnostic = curl_diagnostic(status, stdout, stderr, body, headers_text)
                raise "curl returned no HTTP status. #{diagnostic}"
              end

              response = HttpResponse.new(code, body)
              log_api_response(response, transport: 'curl')
              response
            end
          end
        end
      end

      def http_code_from_headers(headers_text)
        headers_text.to_s.scan(%r{^HTTP/\S+\s+(\d{3})}i).flatten.last.to_s
      end

      def curl_diagnostic(status, stdout, stderr, body, headers_text = nil)
        exit_code = status.respond_to?(:exitstatus) ? status.exitstatus : 'unknown'
        "exit=#{exit_code}, stdout=#{stdout.to_s[0, 300].inspect}, " \
          "stderr=#{stderr.to_s[0, 500].inspect}, headers=#{headers_text.to_s[0, 500].inspect}, " \
          "body=#{body.to_s[0, 500].inspect}"
      end

      def run_curl_command(command)
        return Open3.capture3(*command) unless Gem.win_platform?

        run_curl_command_hidden(command)
      end

      def run_curl_command_hidden(command)
        stdout_file = Tempfile.new(['sketchai_curl_stdout', '.txt'])
        stderr_file = Tempfile.new(['sketchai_curl_stderr', '.txt'])
        batch_file = Tempfile.new(['sketchai_curl_hidden', '.cmd'])
        begin
          require 'win32ole' unless defined?(WIN32OLE)
          stdout_file.close
          stderr_file.close
          batch_file.write("@echo off\r\n")
          batch_file.write("#{command.map { |item| windows_shell_quote(item) }.join(' ')} > #{windows_shell_quote(stdout_file.path)} 2> #{windows_shell_quote(stderr_file.path)}\r\n")
          batch_file.close

          shell = WIN32OLE.new('WScript.Shell')
          hidden_window = 0
          wait_for_completion = true
          exit_code = shell.Run(windows_shell_quote(batch_file.path), hidden_window, wait_for_completion)
          stdout = File.exist?(stdout_file.path) ? File.binread(stdout_file.path) : ''
          stderr = File.exist?(stderr_file.path) ? File.binread(stderr_file.path) : ''
          [stdout, stderr, CurlStatus.new(exit_code.to_i)]
        ensure
          stdout_file.close! rescue nil
          stderr_file.close! rescue nil
          batch_file.close! rescue nil
        end
      rescue StandardError
        stdout_file.close! rescue nil
        stderr_file.close! rescue nil
        batch_file.close! rescue nil
        Open3.capture3(*command)
      end

      def windows_shell_quote(value)
        %("#{value.to_s.gsub('%', '%%').gsub('"', '""')}")
      end

      HttpResponse = Struct.new(:code, :body)
      CurlStatus = Struct.new(:exitstatus) do
        def success?
          exitstatus.to_i.zero?
        end
      end

      def curl_fallback?
        (truthy?(options['curl_fallback']) || workers_dev_request?) && !curl_executable.to_s.empty?
      end

      def prefer_curl_request?(uri)
        curl_fallback? && uri.host.to_s.end_with?('.workers.dev')
      end

      def workers_dev_request?
        URI(@last_request_uri.to_s).host.to_s.end_with?('.workers.dev')
      rescue StandardError
        false
      end

      def truthy?(value)
        value == true || value.to_s.downcase == 'true' || value.to_s == '1'
      end

      def debug_http?
        false
      end

      def curl_executable
        return @curl_executable if defined?(@curl_executable)

        @curl_executable = if Gem.win_platform?
                             windows_curl_candidates.find { |path| File.exist?(path) } || 'curl.exe'
                           else
                             'curl'
                           end
      end

      def windows_curl_candidates
        system_root = ENV['SystemRoot'].to_s.empty? ? 'C:\Windows' : ENV['SystemRoot']
        [
          File.join(system_root, 'Sysnative', 'curl.exe'),
          File.join(system_root, 'System32', 'curl.exe'),
          'C:\Windows\System32\curl.exe',
          'curl.exe'
        ]
      end

      def build_request(method, uri)
        case method.to_s.upcase
        when 'GET'
          Net::HTTP::Get.new(uri.request_uri)
        when 'POST'
          Net::HTTP::Post.new(uri.request_uri)
        else
          raise ArgumentError, "Unsupported HTTP method: #{method}"
        end
      end

      def parse_json(body)
        JSON.parse(body.to_s.empty? ? '{}' : body.to_s)
      rescue JSON::ParserError
        SketchAI.log("[SketchAI API] invalid JSON response: #{body.to_s[0, 500]}") if defined?(SketchAI)
        {}
      end

      def image_inputs(image_base64, reference_images)
        images = []
        images << image_base64 if send_screenshot? && image_base64 && !image_base64.empty?

        Array(reference_images).each do |image|
          value = if image.is_a?(Hash)
                    image[:image_base64] || image['image_base64'] || image[:url] || image['url']
                  else
                    image
                  end
          images << value if value && !value.to_s.empty?
        end

        images
      end

      def send_screenshot?
        !options.key?('send_screenshot') || truthy?(options['send_screenshot'])
      end

      def extract_path(object, path)
        return nil if path.to_s.strip.empty?

        path.to_s.split('.').reduce(object) do |memo, key|
          return nil if memo.nil?

          if memo.is_a?(Array)
            memo[key.to_i]
          elsif memo.is_a?(Hash)
            memo[key] || memo[key.to_sym]
          end
        end
      end

      def extract_image_result(payload, paths: {})
        image_base64 = first_present(
          extract_path(payload, paths[:image_base64]),
          payload['image_base64'],
          payload['b64_json'],
          extract_path(payload, 'image.b64_json'),
          extract_path(payload, 'image.base64'),
          extract_path(payload, 'image_base64.0'),
          extract_path(payload, 'data.0.b64_json'),
          extract_path(payload, 'data.image_base64'),
          extract_path(payload, 'data.images.0.b64_json'),
          extract_path(payload, 'result.b64_json'),
          extract_path(payload, 'result.image_base64')
        )

        image_url = first_present(
          extract_path(payload, paths[:image_url]),
          payload['image_url'],
          payload['url'],
          payload['output_url'],
          payload['result_url'],
          extract_path(payload, 'image.url'),
          extract_path(payload, 'images.0'),
          extract_path(payload, 'images.0.url'),
          extract_path(payload, 'image_urls.0'),
          extract_path(payload, 'data.0.url'),
          extract_path(payload, 'data.image_url'),
          extract_path(payload, 'data.imageUrl'),
          extract_path(payload, 'data.url'),
          extract_path(payload, 'data.output_url'),
          extract_path(payload, 'data.result_url'),
          extract_path(payload, 'data.images.0'),
          extract_path(payload, 'data.images.0.url'),
          extract_path(payload, 'data.image_urls.0'),
          extract_path(payload, 'data.output.0'),
          extract_path(payload, 'data.output.0.url'),
          extract_path(payload, 'data.outputs.0'),
          extract_path(payload, 'data.outputs.0.url'),
          extract_path(payload, 'result.url'),
          extract_path(payload, 'result.image_url'),
          extract_path(payload, 'result.imageUrl'),
          extract_path(payload, 'result.images.0'),
          extract_path(payload, 'result.images.0.url'),
          extract_path(payload, 'result.output.0'),
          extract_path(payload, 'result.output.0.url'),
          extract_path(payload, 'output.0'),
          extract_path(payload, 'output.0.url'),
          extract_path(payload, 'outputs.0'),
          extract_path(payload, 'outputs.0.url'),
          image_url_from_response(payload)
        )

        task_id = first_present(
          extract_path(payload, paths[:task_id]),
          payload['task_id'],
          payload['taskId'],
          payload['id'],
          payload['job_id'],
          payload['jobId'],
          payload['request_id'],
          payload['requestId'],
          payload['prediction_id'],
          extract_path(payload, 'data.task_id'),
          extract_path(payload, 'data.taskId'),
          extract_path(payload, 'data.id'),
          extract_path(payload, 'data.job_id'),
          extract_path(payload, 'data.jobId'),
          extract_path(payload, 'data.request_id'),
          extract_path(payload, 'data.requestId'),
          extract_path(payload, 'data.prediction_id'),
          extract_path(payload, 'result.task_id'),
          extract_path(payload, 'result.taskId'),
          extract_path(payload, 'result.id'),
          extract_path(payload, 'result.job_id'),
          extract_path(payload, 'result.request_id')
        )

        raw_status = first_present(
          extract_path(payload, paths[:status]),
          payload['status'],
          payload['state'],
          payload['successFlag'],
          extract_path(payload, 'data.status'),
          extract_path(payload, 'data.state'),
          extract_path(payload, 'data.successFlag'),
          extract_path(payload, 'result.status'),
          extract_path(payload, 'result.state'),
          image_base64 || image_url ? 'completed' : nil
        )
        status = normalize_task_status(raw_status)

        {
          image_base64: normalize_base64(image_base64),
          image_url: image_url,
          task_id: task_id,
          status: status || 'pending',
          message: error_message(payload)
        }
      end

      def image_url_from_response(payload)
        response = first_present(
          payload['response'],
          extract_path(payload, 'data.response'),
          extract_path(payload, 'data.info.resultImageUrl'),
          extract_path(payload, 'data.response.resultImageUrl'),
          extract_path(payload, 'data.response.originImageUrl'),
          extract_path(payload, 'result.response')
        )

        image_url_from_value(response)
      end

      def image_url_from_value(value)
        return nil if value.nil?
        return image_url_from_value(JSON.parse(value)) if value.is_a?(String) && json_like?(value)
        return value if value.is_a?(String) && url_like?(value)

        if value.is_a?(Array)
          value.each do |item|
            found = image_url_from_value(item)
            return found if found
          end
        elsif value.is_a?(Hash)
          %w[resultImageUrl image_url imageUrl url image output_url originImageUrl].each do |key|
            found = image_url_from_value(value[key] || value[key.to_sym])
            return found if found
          end
          value.each_value do |item|
            found = image_url_from_value(item)
            return found if found
          end
        end

        nil
      rescue JSON::ParserError
        nil
      end

      def json_like?(value)
        text = value.to_s.strip
        text.start_with?('{') || text.start_with?('[')
      end

      def url_like?(value)
        text = value.to_s.strip
        text.start_with?('http://', 'https://', 'data:image/')
      end

      def normalize_task_status(status)
        value = status.to_s.strip.downcase
        return nil if value.empty?

        case value
        when '1', 'success', 'succeeded', 'completed', 'complete', 'done', 'finished', 'finish'
          'completed'
        when '0', 'pending', 'queued', 'created', 'submitted', 'processing', 'running', 'in_progress', 'generating'
          'pending'
        when '-1', '2', '3', 'failed', 'failure', 'error', 'canceled', 'cancelled'
          'failed'
        else
          value
        end
      end

      def normalize_base64(value)
        return nil if value.to_s.strip.empty?

        value.to_s.sub(%r{\Adata:image/[^;]+;base64,}, '')
      end

      def first_present(*values)
        values.find { |value| !value.nil? && !value.to_s.empty? }
      end

      def http_error(response, payload)
        code = response.code.to_s.strip
        detail = error_message(payload)
        detail ||= response_body_hint(response)
        message = friendly_http_error_message(code, detail)
        log_api_error(response, payload, message)
        {
          success: false,
          message: message,
          error_code: http_error_code(response, detail)
        }
      end

      def http_error_code(response, detail = nil)
        return 'AUTH_FAILED' if response.code.to_i == 401 || response.code.to_i == 403
        return 'MODEL_CHANNEL_UNAVAILABLE' if model_channel_unavailable?(response, detail)

        'HTTP_ERROR'
      end

      def friendly_http_error_message(code, detail)
        status = code.to_s.empty? ? 'NO_STATUS' : code.to_s
        return 'AI 服务暂时不可用，请稍后重试或联系管理员。' if status == '503' && model_channel_text?(detail)
        return '卡密无效、已过期或次数已用尽，请检查后重新保存。' if %w[401 403].include?(status)
        return '服务连接异常，请稍后重试或联系管理员。' if status == '405'
        return 'AI 服务暂时不可用，请稍后重试或联系管理员。' if status.start_with?('5')
        return '连接失败：请检查网络或 VPN 后重试。' if status == 'NO_STATUS'

        '生成失败，请稍后重试或联系管理员。'
      end

      def model_channel_unavailable?(response, detail = nil)
        response.code.to_i == 503 && model_channel_text?(detail)
      end

      def model_channel_text?(detail)
        text = detail.to_s.downcase
        text.include?('无可用渠道') ||
          text.include?('no available channel') ||
          text.include?('no channel') ||
          (text.include?('model') && text.include?('channel'))
      end

      def api_payload_error(payload, fallback = 'API returned success=false')
        detail = error_message(payload) || fallback
        log_api_error(HttpResponse.new('200', stringify_message(payload)), payload, detail)
        {
          success: false,
          message: '生成失败，请稍后重试或联系管理员。',
          error_code: 'API_ERROR'
        }
      end

      def response_body_hint(response)
        body = response.respond_to?(:body) ? response.body.to_s.strip : ''
        return 'empty response body' if body.empty?

        body[0, 500]
      end

      def api_success_false?(payload)
        payload.is_a?(Hash) && payload.key?('success') && payload['success'] == false
      end

      def network_error_result(error, action)
        log_api_exception(error, action)
        message =
          if timeout_error?(error)
            '连接超时，请稍后重试。'
          elsif dns_error?(error)
            '连接失败：请检查网络或 DNS 后重试。'
          elsif ssl_error?(error)
            '安全连接失败，请检查网络环境后重试。'
          elsif connection_refused?(error)
            '服务暂时无法连接，请稍后重试或联系管理员。'
          elsif connection_aborted?(error)
            '连接被本地网络软件中断，请检查防火墙、杀毒软件或代理后重试。'
          else
            '网络连接失败，请检查网络后重试。'
          end

        {
          success: false,
          message: message,
          error_code: network_error_code(error)
        }
      end

      def network_error_code(error)
        return 'TIMEOUT' if timeout_error?(error)
        return 'DNS_ERROR' if dns_error?(error)
        return 'SSL_ERROR' if ssl_error?(error)
        return 'CONNECTION_REFUSED' if connection_refused?(error)
        return 'CONNECTION_ABORTED' if connection_aborted?(error)

        'NETWORK_ERROR'
      end

      def retryable_request_error?(error)
        timeout_error?(error) ||
          dns_error?(error) ||
          ssl_error?(error) ||
          connection_refused?(error) ||
          connection_aborted?(error) ||
          error.is_a?(IOError) ||
          error.is_a?(EOFError)
      end

      def timeout_error?(error)
        error.is_a?(Timeout::Error) || error.message.to_s.downcase.include?('timed out')
      end

      def dns_error?(error)
        error.is_a?(SocketError) || error.message.to_s.downcase.include?('getaddrinfo')
      end

      def ssl_error?(error)
        error.is_a?(OpenSSL::SSL::SSLError) || error.message.to_s.downcase.include?('ssl')
      end

      def connection_refused?(error)
        error.is_a?(Errno::ECONNREFUSED) || error.message.to_s.downcase.include?('connection refused')
      end

      def connection_aborted?(error)
        text = error.message.to_s.downcase
        error.is_a?(Errno::ECONNABORTED) ||
          text.include?('connection was aborted') ||
          text.include?('established connection was aborted') ||
          text.include?('forcibly closed')
      end

      def error_message(payload)
        value = first_present(
          payload['message'],
          extract_path(payload, 'error.message'),
          extract_path(payload, 'error.error.message'),
          extract_path(payload, 'data.message'),
          extract_path(payload, 'data.error.message'),
          payload['error']
        )

        stringify_message(value)
      end

      def stringify_message(value)
        return nil if value.nil?
        return value if value.is_a?(String)

        JSON.generate(value)
      rescue StandardError
        value.to_s
      end

      def log_api_error(response, payload, message)
        SketchAI.log("[SketchAI API] #{@last_request_method} official proxy")
        SketchAI.log("[SketchAI API] HTTP #{response.code}: #{preview_text(message, 300)}")
      rescue StandardError
        nil
      end

      def log_api_request(uri, json_body, timeout_seconds: nil)
        write_last_api_log(
          request: {
            method: @last_request_method,
            target: 'official_proxy',
            timeout_seconds: request_timeout_value(timeout_seconds)
          }
        )
        SketchAI.log("[SketchAI API] Request #{@last_request_method} official proxy")
        SketchAI.log("[SketchAI API] Timeout #{request_timeout_value(timeout_seconds)}s")
        return unless debug_http?
        return if json_body.to_s.empty?

        SketchAI.log("[SketchAI API] Payload: #{preview_text(json_body, 1200)}")
      rescue StandardError
        nil
      end

      def log_api_response(response, transport: 'net/http')
        write_last_api_log(
          response: {
            transport: transport,
            status: response.code.to_s,
            elapsed_seconds: elapsed_request_seconds
          }
        )
        SketchAI.log("[SketchAI API] Transport #{transport}")
        SketchAI.log("[SketchAI API] Response HTTP #{response.code} after #{elapsed_request_seconds}s")
        return unless debug_http?

        body = response.respond_to?(:body) ? response.body.to_s : ''
        SketchAI.log("[SketchAI API] Response Body: #{preview_text(body, 1200)}") unless body.empty?
      rescue StandardError
        nil
      end

      def log_api_exception(error, action)
        write_last_api_log(
          error: {
            action: action,
            class: error.class.name,
            message: error.message,
            elapsed_seconds: elapsed_request_seconds
          }
        )
        SketchAI.log("[SketchAI API] #{action} exception after #{elapsed_request_seconds}s: #{error.class}: #{error.message}")
      rescue StandardError
        nil
      end

      def write_last_api_log(data)
        existing = if File.exist?(last_api_log_path)
                     JSON.parse(File.read(last_api_log_path, encoding: 'UTF-8'))
                   else
                     {}
                   end
        existing.merge!('updated_at' => Time.now.iso8601, 'provider' => 'official_proxy')
        existing.merge!(data.transform_keys(&:to_s))
        FileUtils.mkdir_p(File.dirname(last_api_log_path))
        File.write(last_api_log_path, JSON.pretty_generate(existing), encoding: 'UTF-8')
      rescue StandardError => e
        SketchAI.log("[SketchAI API] write last api log failed: #{e.message}") if defined?(SketchAI)
        nil
      end

      def last_api_log_path
        root = ENV['USERPROFILE'] || ENV['HOME'] || '.'
        File.join(root, 'SketchAI_Renderer', 'logs', 'last_api_request.json')
      end

      def safe_json_preview(json_body)
        return nil if json_body.to_s.empty?

        parsed = JSON.parse(json_body)
        redact_large_values(parsed)
      rescue StandardError
        preview_text(json_body, 2000)
      end

      def redact_large_values(value)
        case value
        when Hash
          value.each_with_object({}) { |(key, item), memo| memo[key] = redact_large_values(item) }
        when Array
          value.map { |item| redact_large_values(item) }
        when String
          value.length > 500 ? "[omitted #{value.length} chars]" : value
        else
          value
        end
      end

      def elapsed_request_seconds
        return 0 unless @last_request_started_at

        (Time.now - @last_request_started_at).round(1)
      end

      def preview_text(text, limit = 500)
        compact = text.to_s.gsub(/\s+/, ' ').strip
        compact = compact.gsub(/[A-Za-z0-9+\/=]{180,}/) { |match| "[omitted #{match.length} chars]" }
        compact.length > limit ? "#{compact[0, limit]}..." : compact
      end

      def success_from_payload(payload)
        data = extract_image_result(payload)
        log_result_summary(data)
        {
          success: true,
          task_id: data[:task_id],
          status: data[:status],
          image_base64: data[:image_base64],
          image_url: data[:image_url],
          message: data[:message] || 'Task created'
        }
      end

      def log_result_summary(data)
        SketchAI.log(
          "[SketchAI API] Parsed result: task_id=#{presence_label(data[:task_id])}, " \
          "status=#{data[:status]}, image_url=#{presence_label(data[:image_url])}, " \
          "image_base64=#{data[:image_base64].to_s.empty? ? 'none' : 'present'}"
        )
      rescue StandardError
        nil
      end

      def presence_label(value)
        value.to_s.strip.empty? ? 'none' : 'present'
      end
    end
  end
end
