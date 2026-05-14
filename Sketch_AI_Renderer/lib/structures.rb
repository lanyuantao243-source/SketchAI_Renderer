# frozen_string_literal: true

require 'json'
require 'openssl'
require 'digest'
require 'time'
require 'fileutils'

module SketchAI
  # ============================================================================
  # 配置存储管理器 - 统一管理所有本地配置文件
  # ============================================================================
  class ConfigStore
    DEFAULT_CONFIG_DIR = File.join(
      ENV['APPDATA'] || ENV['HOME'],
      'SketchAI_Renderer'
    ).freeze

    attr_reader :config_dir

    def initialize(config_dir: DEFAULT_CONFIG_DIR)
      @config_dir = config_dir
      FileUtils.mkdir_p(@config_dir)
    end

    # 配置文件路径
    def api_keys_path
      File.join(@config_dir, 'api_keys.json.enc')
    end

    def settings_path
      File.join(@config_dir, 'settings.json')
    end

    def history_dir
      File.join(@config_dir, 'history')
    end

    def reference_cache_dir
      File.join(@config_dir, 'reference_cache')
    end

    # 保存加密的 JSON 数据
    def save_encrypted(data, path)
      json_str = JSON.generate(data)
      encrypted = Encryption.encrypt(json_str)
      signature = Encryption.sign(json_str)
      File.write(path, JSON.generate({ data: encrypted, signature: signature }))
    end

    # 读取并验证加密的 JSON 数据
    def load_encrypted(path)
      return nil unless File.exist?(path)

      stored = JSON.parse(File.read(path))
      encrypted = stored['data']
      signature = stored['signature']

      # 验证数据完整性
      decrypted_json = Encryption.decrypt(encrypted)
      unless Encryption.verify(decrypted_json, signature)
        raise TamperedDataError, '数据可能被篡改，请重新配置'
      end

      JSON.parse(decrypted_json)
    rescue OpenSSL::Cipher::CipherError, TamperedDataError => e
      raise
    rescue => e
      raise ConfigCorruptedError, "配置文件损坏: #{e.message}"
    end

    # 保存普通 JSON 数据（非敏感信息）
    def save_json(data, path)
      File.write(path, JSON.pretty_generate(data))
    end

    # 读取普通 JSON 数据
    def load_json(path)
      return nil unless File.exist?(path)
      JSON.parse(File.read(path))
    rescue JSON::ParserError
      raise ConfigCorruptedError, "配置文件格式错误: #{path}"
    end
  end

  # ============================================================================
  # 卡密配置数据结构
  # ============================================================================
  class ApiKeyConfig
    attr_accessor :api_key, :api_base_url, :timeout, :provider, :model,
                  :provider_options, :created_at, :updated_at

    def initialize(api_key: nil, api_base_url: 'https://api.05lai.eu.cc',
                   timeout: 180, provider: 'openai_compatible', model: 'gpt-image-2',
                   provider_options: {})
      @api_key = api_key
      @api_base_url = api_base_url
      @timeout = timeout
      @provider = provider
      @model = model
      @provider_options = provider_options || {}
      @created_at = Time.now.iso8601
      @updated_at = Time.now.iso8601
    end

    # 序列化为可存储的 hash
    def to_h
      {
        api_key: @api_key,
        api_base_url: @api_base_url,
        timeout: @timeout,
        provider: @provider,
        model: @model,
        provider_options: @provider_options,
        created_at: @created_at,
        updated_at: @updated_at
      }
    end

    # 从 hash 构建
    def self.from_h(hash)
      config = new(
        api_key: hash['api_key'],
        api_base_url: hash['api_base_url'] || 'https://api.05lai.eu.cc',
        timeout: hash['timeout'] || 180,
        provider: hash['provider'] || 'openai_compatible',
        model: hash['model'] || 'gpt-image-2',
        provider_options: hash['provider_options'] || {}
      )
      config.created_at = hash['created_at']
      config.updated_at = hash['updated_at']
      config
    end

    # 保存到加密文件
    def save(store)
      @updated_at = Time.now.iso8601
      store.save_encrypted(to_h, store.api_keys_path)
    end

    # 从加密文件加载
    def self.load(store)
      data = store.load_encrypted(store.api_keys_path)
      return nil unless data
      from_h(data)
    end

    def has_key?
      !@api_key.nil? && !@api_key.empty?
    end
  end

  # ============================================================================
  # 授权信息数据结构
  # ============================================================================
  class UserSettings
    attr_accessor :default_resolution, :lock_aspect_ratio,
                  :output_directory, :auto_capture, :auto_update_preview,
                  :prompt_history_count, :theme, :language

    DEFAULTS = {
      default_resolution: '1024x1024',
      lock_aspect_ratio: true,
      output_directory: File.join(ENV['USERPROFILE'] || ENV['HOME'], 'SketchAI_Output'),
      auto_capture: false,
      auto_update_preview: true,
      prompt_history_count: 10,
      theme: 'system',
      language: 'zh-CN'
    }.freeze

    def initialize(**attrs)
      DEFAULTS.each do |key, default|
        instance_variable_set("@#{key}", attrs[key] || default)
      end
    end

    def to_h
      {
        default_resolution: @default_resolution,
        lock_aspect_ratio: @lock_aspect_ratio,
        output_directory: @output_directory,
        auto_capture: @auto_capture,
        auto_update_preview: @auto_update_preview,
        prompt_history_count: @prompt_history_count,
        theme: @theme,
        language: @language
      }
    end

    def self.from_h(hash)
      new(**hash.transform_keys(&:to_sym))
    end

    def save(store)
      store.save_json(to_h, store.settings_path)
    end

    def self.load(store)
      data = store.load_json(store.settings_path)
      return new unless data
      from_h(data)
    rescue ConfigCorruptedError
      new  # 返回默认设置
    end
  end

  # ============================================================================
  # 自定义异常类
  # ============================================================================
  class TamperedDataError < StandardError; end
  class ConfigCorruptedError < StandardError; end
  class AuthError < StandardError; end
  class ApiError < StandardError; end
end
