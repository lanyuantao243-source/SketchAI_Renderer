# frozen_string_literal: true

require 'cgi'
require 'json'
require 'rbconfig'

module SketchAI
  # Shared helpers for HtmlDialog / WebDialog bridges.
  module UiHelper
    private

    def html_dialog_available?
      defined?(UI::HtmlDialog)
    end

    def callback_params(params)
      return params if params.is_a?(Hash)
      return {} if params.nil?

      text = params.to_s
      return {} if text.strip.empty?

      # WebDialog fallback may URI-encode payloads sent via skp: callbacks.
      text = CGI.unescape(text) if text.match?(/%[0-9A-Fa-f]{2}/)

      JSON.parse(text)
    rescue JSON::ParserError
      { 'value' => text }
    end

    def callback_value(params, key = nil)
      parsed = callback_params(params)
      return parsed[key] if key && parsed.is_a?(Hash) && parsed.key?(key)
      return parsed['value'] if parsed.is_a?(Hash) && parsed.key?('value')

      parsed
    end

    def exec_js(function_name, *args)
      return unless @dialog

      encoded = args.map { |arg| JSON.generate(json_safe_value(arg)) }.join(', ')
      @dialog.execute_script("#{function_name}(#{encoded})")
    rescue StandardError => e
      SketchAI.log("[UiHelper] execute_script failed: #{function_name} - #{e.message}") if defined?(SketchAI)
    end

    def json_safe_value(value)
      case value
      when Hash
        value.each_with_object({}) { |(key, item), memo| memo[key] = json_safe_value(item) }
      when Array
        value.map { |item| json_safe_value(item) }
      when Float
        return '无限制' if value.infinite?
        return nil if value.nan?

        value
      else
        value
      end
    end

    def open_local_file(path)
      return false unless path && File.exist?(path)

      normalized = File.expand_path(path.to_s)
      return open_with_explorer(normalized) if windows?

      normalized = normalized.tr("\\", "/")
      normalized = "/#{normalized}" unless normalized.start_with?("/")
      escaped = CGI.escape(normalized).gsub("+", "%20").gsub("%2F", "/").gsub("%3A", ":")
      UI.openURL("file://#{escaped}")
      true
    rescue StandardError => e
      SketchAI.log("[UiHelper] open_local_file failed: #{e.message}") if defined?(SketchAI)
      false
    end

    def open_url(url)
      text = url.to_s.strip
      return false unless text.start_with?('http://', 'https://', 'data:image/')

      UI.openURL(text)
      true
    rescue StandardError => e
      SketchAI.log("[UiHelper] open_url failed: #{e.message}") if defined?(SketchAI)
      false
    end

    def open_with_explorer(path)
      win_path = path.to_s.tr("/", "\\")
      pid = spawn('explorer.exe', win_path)
      Process.detach(pid)
      true
    rescue StandardError => e
      SketchAI.log("[UiHelper] explorer open failed: #{e.message}") if defined?(SketchAI)
      false
    end

    def windows?
      RbConfig::CONFIG['host_os'].to_s.match?(/mswin|mingw|cygwin/i)
    end

    def bind_dialog_lifecycle(owner_class, instance = self)
      return unless @dialog && owner_class

      release = proc do
        if owner_class.respond_to?(:active_instance=) &&
           owner_class.respond_to?(:active_instance) &&
           owner_class.active_instance.equal?(instance)
          owner_class.active_instance = nil
        end
      end

      if @dialog.respond_to?(:set_on_closed)
        @dialog.set_on_closed(&release)
      elsif @dialog.respond_to?(:set_on_close)
        @dialog.set_on_close(&release)
      end
    rescue StandardError => e
      SketchAI.log("[UiHelper] bind_dialog_lifecycle failed: #{e.message}") if defined?(SketchAI)
    end
  end
end
