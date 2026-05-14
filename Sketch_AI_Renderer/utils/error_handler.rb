# frozen_string_literal: true

require 'fileutils'

module SketchAI
  # ============================================================================
  # 错误处理模块 - 统一错误分类、友好提示、自动修复
  #
  # 覆盖错误场景：
  # - 网络异常、API 密钥无效、API 余额不足、超时
  # - 配置文件损坏、图片保存失败
  # ============================================================================
  module ErrorHandler
    class ErrorType
      NETWORK_ERROR = 'NETWORK_ERROR'
      API_KEY_INVALID = 'API_KEY_INVALID'
      API_KEY_EXPIRED = 'API_KEY_EXPIRED'
      INSUFFICIENT_BALANCE = 'INSUFFICIENT_BALANCE'
      TIMEOUT = 'TIMEOUT'
      CONFIG_CORRUPTED = 'CONFIG_CORRUPTED'
      IMAGE_SAVE_FAILED = 'IMAGE_SAVE_FAILED'
      NO_MODEL = 'NO_MODEL'
      UNKNOWN = 'UNKNOWN'
    end

    ERROR_MESSAGES = {
      ErrorType::NETWORK_ERROR => {
        message: '无法连接到服务器，请检查网络连接',
        suggestion: '1. 检查网络是否正常\n2. 尝试重启 SketchUp\n3. 联系技术支持'
      },
      ErrorType::API_KEY_INVALID => {
        message: 'API 密钥无效',
        suggestion: '请在设置中重新配置正确的 API 密钥'
      },
      ErrorType::API_KEY_EXPIRED => {
        message: 'API 密钥已过期',
        suggestion: '请联系客服获取新的 API 密钥'
      },
      ErrorType::INSUFFICIENT_BALANCE => {
        message: '账户余额不足',
        suggestion: '请充值后重试，或联系客服'
      },
      ErrorType::TIMEOUT => {
        message: '请求超时，服务器响应时间过长',
        suggestion: '1. 稍后重试\n2. 在设置中增加超时时间'
      },
      ErrorType::CONFIG_CORRUPTED => {
        message: '配置文件损坏，已重置为默认配置',
        suggestion: '请重新设置 API 密钥和授权信息'
      },
      ErrorType::IMAGE_SAVE_FAILED => {
        message: '图片保存失败',
        suggestion: '1. 检查输出目录权限\n2. 确保磁盘空间充足'
      },
      ErrorType::NO_MODEL => {
        message: '没有打开的 SketchUp 模型',
        suggestion: '请先打开或创建一个 SketchUp 模型'
      },
      ErrorType::UNKNOWN => {
        message: '发生未知错误',
        suggestion: '请查看日志或联系技术支持'
      }
    }.freeze

    class << self
      # 根据异常获取友好错误信息
      def friendly_message(error, error_code = nil)
        return format_error(ErrorType::NETWORK_ERROR) if network_error?(error)
        return format_error(ErrorType::TIMEOUT) if timeout_error?(error)

        case error_code
        when 'AUTH_FAILED', 'INVALID_KEY'
          format_error(ErrorType::API_KEY_INVALID)
        when 'KEY_EXPIRED'
          format_error(ErrorType::API_KEY_EXPIRED)
        when 'INSUFFICIENT_BALANCE'
          format_error(ErrorType::INSUFFICIENT_BALANCE)
        when 'BAD_REQUEST'
          format_error(ErrorType::UNKNOWN, error.message)
        when 'NETWORK_ERROR'
          format_error(ErrorType::NETWORK_ERROR)
        when 'TIMEOUT'
          format_error(ErrorType::TIMEOUT)
        when 'CONFIG_CORRUPTED'
          format_error(ErrorType::CONFIG_CORRUPTED)
        when 'IMAGE_SAVE_FAILED'
          format_error(ErrorType::IMAGE_SAVE_FAILED)
        else
          format_error(ErrorType::UNKNOWN, error.message)
        end
      end

      # 判断是否为网络错误
      def network_error?(error)
        return true if error.is_a?(Errno::ECONNREFUSED)
        return true if error.is_a?(Errno::EHOSTUNREACH)
        return true if error.message.include?('connection')
        return true if error.message.include?('network')

        false
      end

      # 判断是否为超时错误
      def timeout_error?(error)
        return true if error.is_a?(Timeout::Error)
        return true if error.message.include?('timeout')

        false
      end

      # 处理配置损坏
      def handle_config_corrupted(config_store)
        config_file = config_store.settings_path
        if File.exist?(config_file)
          backup_path = "#{config_file}.backup.#{Time.now.strftime('%Y%m%d%H%M%S')}"
          FileUtils.cp(config_file, backup_path)
          SketchAI.log "[ErrorHandler] 配置文件已备份到: #{backup_path}"
        end

        default_settings = {
          default_resolution: '1024x1024',
          lock_aspect_ratio: true,
          aspect_ratio: '1:1',
          auto_capture: false,
          auto_update_preview: true,
          prompt_history_count: 10,
          theme: 'system',
          language: 'zh-CN'
        }
        config_store.save_json(default_settings, config_file)

        {
          success: false,
          message: '配置文件已损坏，已重置为默认配置',
          handled: true
        }
      end

      # 记录错误日志
      def log_error(error, context = {})
        msg = "[ErrorHandler] #{error.class}: #{error.message}"
        msg += " | Context: #{context}" unless context.empty?
        SketchAI.log msg
        SketchAI.log error.backtrace.join("\n") if error.backtrace
        warn msg
      end

      private

      def format_error(type, detail = nil)
        info = ERROR_MESSAGES[type] || ERROR_MESSAGES[ErrorType::UNKNOWN]
        msg = info[:message]
        msg += " (#{detail})" if detail
        {
          message: msg,
          suggestion: info[:suggestion],
          type: type
        }
      end
    end
  end

  # ============================================================================
  # 统一错误异常类
  # ============================================================================
  class APIError < StandardError
    attr_reader :error_code, :suggestion

    def initialize(message, error_code = nil, suggestion = nil)
      super(message)
      @error_code = error_code
      @suggestion = suggestion
    end
  end

  class NetworkError < StandardError; end
  class TimeoutError < StandardError; end
  class ConfigError < StandardError; end
end
