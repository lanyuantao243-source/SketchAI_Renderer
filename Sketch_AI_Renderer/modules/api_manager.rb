# frozen_string_literal: true

require 'json'
require 'uri'

module SketchAI
  # API manager with pluggable third-party providers.
  class ApiManager
    DEFAULT_PROVIDER = 'openai_compatible'
    DEFAULT_BASE_URL = 'https://api.05lai.eu.cc'
    DEFAULT_TIMEOUT = 180
    LOCKED_MODEL = 'gpt-image-2'
    LOCKED_PROVIDER_OPTIONS = {
      'generate_endpoint' => '/',
      'verify_endpoint' => '/',
      'response_format' => '',
      'image_input_mode' => 'data_url_images',
      'gpt_image_2_safe_size' => true,
      'download_auth' => false
    }.freeze
    ARCHITECTURE_SYSTEM_PROMPT = 'Strictly maintain original architectural geometry, exact perspective, do not add or remove structural elements, highly detailed architectural visualization,'
    ARCHITECTURE_NEGATIVE_PROMPT = 'mutated structure, changed geometry, bad proportions, missing walls, disconnected lines, hallucinatory architecture'
    VALID_URL_SCHEMES = %w[http https].freeze

    PROVIDERS = {
      'openai_compatible' => Providers::OpenAICompatibleProvider
    }.freeze

    attr_reader :config_store, :config

    def initialize(config_store:)
      @config_store = config_store
      @config = load_config
      enforce_locked_config(save: true)
    end

    def provider
      DEFAULT_PROVIDER
    end

    def provider=(value)
      enforce_locked_config(save: false)
    end

    def provider_names
      [DEFAULT_PROVIDER]
    end

    def provider_instance
      provider_class = PROVIDERS[provider] || PROVIDERS[DEFAULT_PROVIDER]
      provider_class.new(@config)
    end

    def set_api_key(api_key, base_url: nil, timeout: nil, provider: nil, model: nil, provider_options: nil)
      key = api_key.to_s.strip
      keep_existing_key = key.empty? || masked_key_value?(key)
      return { success: false, message: "\u8bf7\u5148\u8f93\u5165\u5361\u5bc6" } if keep_existing_key && @config.api_key.to_s.strip.empty?

      @config.api_key = key unless keep_existing_key
      @config.timeout = sanitize_timeout(timeout) if timeout
      enforce_locked_config(save: false)
      @config.save(@config_store)

      { success: true, message: keep_existing_key ? "\u5361\u5bc6\u914d\u7f6e\u5df2\u4fdd\u5b58" : "\u5361\u5bc6\u5df2\u4fdd\u5b58" }
    end

    def update_provider(provider: nil, base_url: nil, model: nil, options: nil)
      enforce_locked_config(save: false)
      @config.save(@config_store)
      { success: false, message: 'API 服务配置由官方代理保护，用户端不能修改' }
    end

    def api_key
      @config.api_key
    end

    def configured?
      provider_instance.configured?
    end

    def reset_key
      @config.api_key = nil
      enforce_locked_config(save: false)
      @config.save(@config_store)
      { success: true, message: "\u5361\u5bc6\u5df2\u6e05\u9664" }
    end

    def timeout
      sanitize_timeout(@config.timeout)
    end

    def set_timeout(seconds)
      @config.timeout = sanitize_timeout(seconds)
      @config.save(@config_store)
      { success: true, timeout: @config.timeout }
    end

    def base_url
      DEFAULT_BASE_URL
    end

    def set_base_url(url)
      enforce_locked_config(save: false)
      @config.save(@config_store)
      { success: false, message: 'API 服务地址由官方代理保护，用户端不能修改' }
    end

    def model
      LOCKED_MODEL
    end

    def provider_options
      LOCKED_PROVIDER_OPTIONS.dup
    end

    def config_summary
      {
        configured: configured?,
        provider: 'official_proxy',
        providers: [],
        base_url: '',
        timeout: timeout,
        model: '',
        provider_options: {},
        key_preview: masked_key(@config.api_key)
      }
    end

    def verify_key(api_key = nil)
      key = api_key.to_s.strip
      key = nil if key.empty? || masked_key_value?(key)
      provider_instance.verify_key(key)
    end

    def generate_image(prompt:, image_base64: nil, reference_images: [], resolution: '1K', aspect_ratio: '1:1',
                       lineart_base64: nil, control_weight: nil)
      prompt_text = prompt.to_s.strip
      return { success: false, message: "\u8bf7\u5148\u8f93\u5165\u63cf\u8ff0\u8bcd", error_code: 'INVALID_PROMPT' } if prompt_text.empty?
      return { success: false, message: "\u8bf7\u5148\u5728\u8bbe\u7f6e\u91cc\u586b\u5199\u5e76\u4fdd\u5b58\u5361\u5bc6", error_code: 'AUTH_FAILED' } unless configured?

      provider = provider_instance
      args = {
        prompt: enforced_prompt(prompt_text),
        negative_prompt: ARCHITECTURE_NEGATIVE_PROMPT,
        image_base64: image_base64,
        reference_images: reference_images,
        resolution: resolution,
        aspect_ratio: aspect_ratio
      }
      controlnet = controlnet_payload(lineart_base64: lineart_base64, control_weight: control_weight)
      args.merge!(controlnet) if provider_supports_controlnet?(provider) && controlnet[:lineart_base64]

      provider.generate_image(**args)
    end

    def check_task_status(task_id)
      provider_instance.check_task_status(task_id)
    end

    private

    def load_config
      ApiKeyConfig.load(@config_store) || ApiKeyConfig.new(
        api_base_url: DEFAULT_BASE_URL,
        timeout: DEFAULT_TIMEOUT,
        provider: DEFAULT_PROVIDER,
        model: LOCKED_MODEL,
        provider_options: LOCKED_PROVIDER_OPTIONS
      )
    rescue ConfigCorruptedError, TamperedDataError, Encryption::EncryptionError => e
      SketchAI.log("API config reset: #{e.message}") if defined?(SketchAI) && SketchAI.respond_to?(:log)
      ApiKeyConfig.new(
        api_base_url: DEFAULT_BASE_URL,
        timeout: DEFAULT_TIMEOUT,
        provider: DEFAULT_PROVIDER,
        model: LOCKED_MODEL,
        provider_options: LOCKED_PROVIDER_OPTIONS
      )
    end

    def enforce_locked_config(save: false)
      changed = @config.api_base_url != DEFAULT_BASE_URL ||
                @config.provider != DEFAULT_PROVIDER ||
                @config.model != LOCKED_MODEL ||
                @config.provider_options != LOCKED_PROVIDER_OPTIONS

      @config.api_base_url = DEFAULT_BASE_URL
      @config.provider = DEFAULT_PROVIDER
      @config.model = LOCKED_MODEL
      @config.provider_options = LOCKED_PROVIDER_OPTIONS.dup
      @config.save(@config_store) if save && changed
      @config
    end

    def sanitize_timeout(value)
      seconds = value.to_i
      return DEFAULT_TIMEOUT if seconds <= 0

      [[seconds, 180].max, 300].min
    end

    def normalize_provider(value)
      key = value.to_s.strip
      PROVIDERS.key?(key) ? key : DEFAULT_PROVIDER
    end

    def parse_provider_options(value)
      case value
      when Hash
        { success: true, value: deep_stringify_keys(value) }
      when nil
        { success: true, value: {} }
      else
        parsed = JSON.parse(value.to_s.empty? ? '{}' : value.to_s)
        return { success: false, message: 'Provider options must be a JSON object' } unless parsed.is_a?(Hash)

        { success: true, value: deep_stringify_keys(parsed) }
      end
    rescue JSON::ParserError
      { success: false, message: 'Provider options JSON is invalid' }
    end

    def validate_base_url(url, default:)
      value = url.to_s.strip
      value = default if value.empty?
      value = value.sub(%r{/+\z}, '')

      begin
        uri = URI.parse(value)
      rescue URI::InvalidURIError
        return { success: false, message: 'Base URL is invalid' }
      end

      return { success: false, message: 'Base URL must start with http:// or https://' } unless VALID_URL_SCHEMES.include?(uri.scheme)
      return { success: false, message: 'Base URL host is missing' } if uri.host.to_s.strip.empty?

      { success: true, value: value }
    end

    def deep_stringify_keys(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), result|
          result[key.to_s] = deep_stringify_keys(item)
        end
      when Array
        value.map { |item| deep_stringify_keys(item) }
      else
        value
      end
    end

    def controlnet_payload(lineart_base64:, control_weight:)
      weight = sanitize_control_weight(control_weight || provider_options['control_weight'] || provider_options['controlnet_weight'])
      {
        lineart_base64: lineart_base64.to_s.strip.empty? ? nil : lineart_base64.to_s,
        control_weight: weight
      }
    end

    def enforced_prompt(prompt)
      user_prompt = prompt.to_s.strip
      return ARCHITECTURE_SYSTEM_PROMPT if user_prompt.empty?
      return user_prompt if user_prompt.start_with?(ARCHITECTURE_SYSTEM_PROMPT)

      "#{ARCHITECTURE_SYSTEM_PROMPT} #{user_prompt}"
    end

    def sanitize_control_weight(value)
      number = value.nil? || value.to_s.strip.empty? ? 0.9 : value.to_f
      [[number, 0.0].max, 1.0].min
    end

    def provider_supports_controlnet?(provider)
      provider.method(:generate_image).parameters.any? { |kind, name| [:key, :keyreq].include?(kind) && name == :lineart_base64 }
    rescue StandardError
      false
    end

    def masked_key(key)
      token = key.to_s.strip
      return 'Not set' if token.empty?
      return ('*' * token.length) if token.length <= 8

      "#{token[0, 4]}****#{token[-4, 4]}"
    end

    def masked_key_value?(key)
      token = key.to_s.strip
      token.include?('****') || token.match?(/\A\*+\z/)
    end
  end
end

