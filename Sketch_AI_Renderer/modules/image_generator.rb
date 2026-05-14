# frozen_string_literal: true

require 'base64'
require 'fileutils'
require 'thread'
require 'time'
require 'net/http'
require 'uri'

module SketchAI
  # ============================================================================
  # 图像生成核心模块 - 组装参数、调用 API、保存结果
  #
  # 设计思路：
  # - 统一入口 generate()，内部串联：截图 → 提示词 → 参考图 → API 调用 → 保存
  # - Rendering credits are deducted by the official proxy after upstream success.
  # - 所有生成记录自动写入 HistoryManager
  # - 支持二次生成（分辨率升级 1.5x / 2x）
  # ============================================================================
  class ImageGenerator
    CancellationError = Class.new(StandardError)

    # 默认输出目录
    DEFAULT_OUTPUT_DIR = File.join(
      ENV['USERPROFILE'] || ENV['HOME'] || '.',
      'SketchAI_Renderer',
      'outputs'
    ).freeze

    attr_reader :api_manager, :capture_module, :prompt_manager, :reference_manager, :history_manager,
                :output_dir,
                :last_result

    # --------------------------------------------------------------------------
    # 初始化
    # --------------------------------------------------------------------------
    def initialize(api_manager:, capture_module:, prompt_manager: nil,
                   reference_manager: nil, history_manager: nil,
                   output_dir: nil)
      @api_manager      = api_manager
      @capture_module   = capture_module
      @prompt_manager   = prompt_manager
      @reference_manager = reference_manager
      @history_manager  = history_manager
      @output_dir       = output_dir || DEFAULT_OUTPUT_DIR
      @last_result      = nil
      @is_generating    = false
      @state_mutex      = Mutex.new
      @current_generation_id = 0
      @cancel_requested = false
      @status_stage     = 'idle'
      @status_text      = '空闲'
      @status_log       = []
      @current_started_at = nil
      @last_progress_at = nil
      @progress_callback = nil

      FileUtils.mkdir_p(@output_dir)
    end

    # --------------------------------------------------------------------------
    # 公开接口：执行生成
    # --------------------------------------------------------------------------
    # 参数：
    #   prompt:        提示词（nil 则使用 prompt_manager 当前值）
    #   resolution:    分辨率 "1024x1024"
    #   aspect_ratio:  生成比例 "1:1" / "16:9" / "9:16"
    #   screenshot:    截图路径（nil 则自动捕获）
    #   reference_images: 参考图列表（nil 则使用 reference_manager 当前列表）
    # 返回：
    #   { success: true, path: "...", thumbnail: "..." }
    #   或 { success: false, message: "...", error_code: "..." }
    def generate(prompt: nil, resolution: '1024x1024', aspect_ratio: '1:1', screenshot: nil,
                 reference_images: nil, control_weight: nil, &progress_callback)
      # 1. 前置校验
      precheck = pre_generate_check
      return precheck unless precheck[:success]

      # 防止重复点击
      job_id = begin_generation(progress_callback)
      return { success: false, message: '正在生成中，请稍候...' } unless job_id

      begin
        update_generation_progress(job_id, '正在准备输入图像...', stage: 'preparing')
        check_cancelled!(job_id)

        # 2. 捕获截图
        screenshot_result = capture_screenshot(screenshot)
        return screenshot_result unless screenshot_result[:success]

        # 3. 获取提示词
        update_generation_progress(job_id, '正在整理提示词...', stage: 'prompt')
        check_cancelled!(job_id)
        prompt_text = prompt || @prompt_manager&.current_prompt
        return { success: false, message: '提示词不能为空' } if prompt_text.to_s.strip.empty?

        # 4. 获取参考图
        update_generation_progress(job_id, '正在整理参考图...', stage: 'references')
        check_cancelled!(job_id)
        ref_images_data = reference_images || (@reference_manager&.to_api_format || [])

        # 5. 创建历史记录
        record = create_history_record(prompt_text, ref_images_data, resolution)

        # 6. 读取截图并转 Base64
        update_generation_progress(job_id, '正在读取截图并编码...', stage: 'encoding')
        check_cancelled!(job_id)
        image_base64 = file_to_base64(screenshot_result[:path])

        SketchAI.log "[SketchAI] 截图路径: #{screenshot_result[:path]}"
        SketchAI.log "[SketchAI] Base64长度: #{image_base64 ? image_base64.length : 0}"

        unless image_base64
          mark_history_failed(record, '截图读取失败')
          return { success: false, message: '截图读取失败' }
        end

        lineart_base64 = nil
        if controlnet_enabled?
          update_generation_progress(job_id, '正在生成 ControlNet 线稿图...', stage: 'controlnet')
          check_cancelled!(job_id)
          lineart_result = @capture_module.capture_for_controlnet(width: 1024, height: 1024)
          unless lineart_result[:success]
            mark_history_failed(record, lineart_result[:message])
            return { success: false, message: lineart_result[:message] }
          end
          lineart_base64 = file_to_base64(lineart_result[:path])
          SketchAI.log "[SketchAI] ControlNet线稿路径: #{lineart_result[:path]}" if defined?(SketchAI)
          SketchAI.log "[SketchAI] ControlNet线稿Base64长度: #{lineart_base64 ? lineart_base64.length : 0}" if defined?(SketchAI)
        end

        # 7. 转换分辨率格式
        res = case resolution.to_s
              when '1024x1024', '1K' then '1K'
              when '2048x2048', '2K' then '2K'
              when '4096x4096', '4K' then '4K'
              else '1K'
              end

        SketchAI.log "[SketchAI] 准备调用API, prompt: #{prompt_text[0..50]}..."

        # 调用 API。临时网络抖动时自动重试 1 次，鉴权/配置错误不重试。
        api_result = request_generation_with_retry(
          {
            prompt: prompt_text,
            image_base64: image_base64,
            reference_images: ref_images_data,
            resolution: res,
            aspect_ratio: aspect_ratio,
            lineart_base64: lineart_base64,
            control_weight: control_weight || default_control_weight
          },
          job_id: job_id
        )
        check_cancelled!(job_id)

        unless api_result[:success]
          mark_history_failed(record, api_result[:message])
          return { success: false, message: api_result[:message], error_code: api_result[:error_code] }
        end

        # 8. 兼容同步/异步两种返回模式
        final_result = if valid_image_base64?(api_result[:image_base64])
                         update_generation_progress(job_id, 'AI 已返回结果，正在保存图片...', stage: 'saving')
                         { success: true, image_base64: api_result[:image_base64] }
                       elsif api_result[:image_url]
                         update_generation_progress(job_id, 'AI 已返回图片地址，正在下载结果...', stage: 'downloading')
                         image_data = download_image(api_result[:image_url], job_id: job_id)
                         image_data ? { success: true, image_base64: image_data } : remote_image_result(api_result[:image_url])
                       elsif api_result[:image_base64]
                         { success: false, message: 'AI 返回的图片 Base64 无效，且没有可下载图片地址' }
                       elsif api_result[:task_id]
                         update_generation_progress(job_id, 'AI 已受理任务，正在轮询进度...', stage: 'polling')
                         poll_for_result(api_result[:task_id], job_id: job_id)
                       else
                         { success: false, message: api_result[:message] || 'AI 未返回图片数据或任务 ID' }
                       end
        check_cancelled!(job_id)

        unless final_result[:success]
          mark_history_failed(record, final_result[:message])
          return final_result
        end

        # 9. 保存生成结果；如果远程图片下载失败，则保留 URL 供用户直接打开。
        output_path = final_result[:remote_url]
        unless output_path
          update_generation_progress(job_id, '正在保存生成图片到本地...', stage: 'saving')
          output_path = save_generated_image(final_result[:image_base64], resolution)
          unless output_path
            mark_history_failed(record, '结果保存失败')
            return { success: false, message: '结果保存失败' }
          end
        end

        # 9. 标记成功
        mark_history_success(record, output_path)

        # 10. 保存提示词历史
        @prompt_manager&.save_prompt(prompt_text)

        complete_message = final_result[:remote_url] ? '生成完成，但本地下载失败，已保留远程图片链接' : '生成完成，正在刷新界面...'
        update_generation_progress(job_id, complete_message, stage: 'completed', level: 'success')
        @last_result = { success: true, path: output_path, thumbnail: record.thumbnail_path, remote_url: final_result[:remote_url] }
        @last_result
      rescue CancellationError => e
        update_generation_progress(job_id, e.message, stage: 'cancelled', level: 'warning')
        { success: false, message: e.message, error_code: 'CANCELLED' }
      rescue StandardError => e
        SketchAI.log("[SketchAI] generation exception: #{e.class}: #{e.message}") if defined?(SketchAI)
        update_generation_progress(job_id, '生成失败，请稍后重试或联系管理员。', stage: 'error', level: 'error')
        { success: false, message: '生成失败，请稍后重试或联系管理员。' }
      ensure
        finish_generation(job_id)
      end
    end

    # --------------------------------------------------------------------------
    # 重新生成（使用上次参数）
    # --------------------------------------------------------------------------
    def regenerate_last
      return { success: false, message: '没有可重新生成的记录' } unless @history_manager

      last_record = @history_manager.all.first
      return { success: false, message: '没有历史记录' } unless last_record

      generate(
        prompt: last_record.prompt,
        resolution: last_record.resolution,
        reference_images: last_record.reference_images
      )
    end

    # --------------------------------------------------------------------------
    # 分辨率升级（二次生成）
    # --------------------------------------------------------------------------
    # 对已生成的图片进行二次放大（1.5x 或 2x）
    def upscale(image_path, multiplier: 2.0)
      return { success: false, message: '原图不存在' } unless File.exist?(image_path)

      # 读取原图转 Base64
      original_base64 = file_to_base64(image_path)
      return { success: false, message: '原图读取失败' } unless original_base64

      # 计算新分辨率
      original_res = extract_resolution_from_path(image_path) || '1024x1024'
      orig_w, orig_h = original_res.split('x').map(&:to_i)
      new_w = (orig_w * multiplier).to_i
      new_h = (orig_h * multiplier).to_i
      new_resolution = "#{new_w}x#{new_h}"

      history_record = @history_manager&.all&.find { |item| item.output_path == image_path }
      prompt_text = history_record&.prompt || 'upscale, high resolution, detailed'

      api_result = @api_manager.generate_image(
        prompt: prompt_text,
        image_base64: original_base64,
        reference_images: [],
        resolution: new_resolution
      )

      return { success: false, message: api_result[:message] } unless api_result[:success]

      final_result = if valid_image_base64?(api_result[:image_base64])
                       { success: true, image_base64: api_result[:image_base64] }
                      else
                       poll_for_result(api_result[:task_id])
                     end
      return final_result unless final_result[:success]

      # 保存放大后的图片
      upscaled_path = save_generated_image(final_result[:image_base64], new_resolution, suffix: "_#{multiplier}x")
      return { success: false, message: '放大结果保存失败' } unless upscaled_path

      { success: true, path: upscaled_path, resolution: new_resolution }
    end

    # --------------------------------------------------------------------------
    # 状态查询
    # --------------------------------------------------------------------------
    def generating?
      @state_mutex.synchronize { @is_generating }
    end

    def generation_state
      @state_mutex.synchronize { generation_state_locked }
    end

    def cancel_current_generation!
      snapshot = nil

      @state_mutex.synchronize do
        return { success: false, message: '当前没有正在执行的生成任务' } unless @is_generating

        @cancel_requested = true
        @status_stage = 'cancelling'
        @status_text = '已请求取消，等待当前网络请求结束...'
        @last_progress_at = Time.now
        append_log_locked(@status_text, level: 'warning')
        snapshot = generation_state_locked
      end

      emit_progress_snapshot(snapshot)
      { success: true, message: '已请求取消，等待当前步骤结束' }
    end

    def force_reset_generation!
      snapshot = nil

      @state_mutex.synchronize do
        @current_generation_id += 1
        @is_generating = false
        @cancel_requested = false
        @progress_callback = nil
        @current_started_at = nil
        @last_progress_at = Time.now
        @status_stage = 'idle'
        @status_text = '已强制恢复，可以重新生成'
        @status_log = []
        append_log_locked('用户执行了强制恢复，旧任务结果将被忽略', level: 'warning')
        snapshot = generation_state_locked
      end

      emit_progress_snapshot(snapshot)
      { success: true, message: '已强制恢复生成状态，可以重新开始' }
    end

    # --------------------------------------------------------------------------
    # 私有方法
    # --------------------------------------------------------------------------
    private

    def begin_generation(progress_callback)
      snapshot = nil
      job_id = nil

      @state_mutex.synchronize do
        return nil if @is_generating

        @current_generation_id += 1
        job_id = @current_generation_id
        @is_generating = true
        @cancel_requested = false
        @progress_callback = progress_callback
        @current_started_at = Time.now
        @last_progress_at = @current_started_at
        @status_stage = 'starting'
        @status_text = '已开始生成任务'
        @status_log = []
        append_log_locked(@status_text)
        snapshot = generation_state_locked
      end

      emit_progress_snapshot(snapshot)
      job_id
    end

    def finish_generation(job_id)
      snapshot = nil

      @state_mutex.synchronize do
        return unless @current_generation_id == job_id

        @is_generating = false
        @cancel_requested = false
        @progress_callback = nil
        snapshot = generation_state_locked
      end

      emit_progress_snapshot(snapshot)
    end

    def update_generation_progress(job_id, message, stage: nil, level: 'info')
      snapshot = nil

      @state_mutex.synchronize do
        return unless @current_generation_id == job_id

        @status_stage = stage if stage
        @status_text = message if message
        @last_progress_at = Time.now
        append_log_locked(message, level: level)
        snapshot = generation_state_locked
      end

      emit_progress_snapshot(snapshot)
    end

    def with_generation_heartbeat(job_id, message, stage:, interval: 20)
      return yield unless job_id

      started_at = Time.now
      stopped = false
      heartbeat = Thread.new do
        Thread.current.abort_on_exception = false

        loop do
          sleep interval
          break if stopped

          elapsed = (Time.now - started_at).to_i
          update_generation_progress(job_id, "#{message}（已等待 #{elapsed} 秒）...", stage: stage)
        rescue CancellationError
          break
        rescue StandardError => e
          SketchAI.log("[SketchAI] generation heartbeat failed: #{e.message}") if defined?(SketchAI)
        end
      end

      yield
    ensure
      stopped = true
      heartbeat&.wakeup rescue nil
    end

    def emit_progress_snapshot(snapshot)
      return unless snapshot

      callback = @state_mutex.synchronize { @progress_callback }
      callback&.call(snapshot)
    rescue StandardError => e
      SketchAI.log("[SketchAI] progress callback failed: #{e.message}") if defined?(SketchAI)
    end

    def append_log_locked(message, level: 'info')
      return if message.to_s.strip.empty?
      return if @status_log.last && @status_log.last[:message] == message && @status_log.last[:level] == level

      @status_log << {
        time: Time.now.strftime('%H:%M:%S'),
        level: level,
        message: message
      }
      @status_log = @status_log.last(15)
    end

    def generation_state_locked
      {
        job_id: @current_generation_id,
        generating: @is_generating,
        cancel_requested: @cancel_requested,
        stage: @status_stage,
        message: @status_text,
        started_at: @current_started_at&.iso8601,
        last_progress_at: @last_progress_at&.iso8601,
        elapsed_seconds: @current_started_at ? (Time.now - @current_started_at).to_i : 0,
        status_log: @status_log.map(&:dup)
      }
    end

    def check_cancelled!(job_id)
      stale = false
      cancelled = false

      @state_mutex.synchronize do
        if @current_generation_id != job_id
          stale = true
        elsif @cancel_requested
          @status_stage = 'cancelled'
          @status_text = '已取消当前生成任务'
          @last_progress_at = Time.now
          append_log_locked(@status_text, level: 'warning')
          cancelled = true
        end
      end

      raise CancellationError, '已忽略过期生成任务' if stale
      raise CancellationError, '已取消当前生成任务' if cancelled
    end

    # 轮询等待生成结果
    def poll_for_result(task_id, job_id: nil, max_attempts: 60, interval: 3)
      attempt = 0

      while attempt < max_attempts
        check_cancelled!(job_id) if job_id
        sleep_with_cancel(job_id, interval) if attempt > 0

        result = @api_manager.check_task_status(task_id)

        unless result[:success]
          SketchAI.log "[SketchAI] 查询失败: #{result[:message]}" if defined?(Sketchup)
          return result
        end

        status = result[:status].to_s.downcase
        SketchAI.log "[SketchAI] 状态: #{status}, attempt: #{attempt}/#{max_attempts}" if defined?(Sketchup)

        case status
        when 'completed', 'success', 'succeeded', 'done', 'finished', 'finish'
          return { success: true, image_base64: result[:image_base64] } if valid_image_base64?(result[:image_base64])

          if result[:image_url]
            update_generation_progress(job_id, '任务已完成，正在下载生成结果...', stage: 'downloading') if job_id
            image_data = download_image(result[:image_url], job_id: job_id)
            return { success: true, image_base64: image_data } if image_data
            return remote_image_result(result[:image_url])
          end
          return { success: false, message: '生成完成但未返回图片数据' }
        when 'failed', 'error', 'canceled', 'cancelled'
          return { success: false, message: result[:message] || '图片生成失败' }
        when 'pending', 'queued', 'created', 'submitted', 'processing', 'running', 'in_progress', 'generating', ''
          update_generation_progress(job_id, "AI 正在生成中（#{attempt + 1}/#{max_attempts}）...", stage: 'polling') if job_id
          attempt += 1
        else
          SketchAI.log "[SketchAI] 未知状态: #{status}" if defined?(Sketchup)
          update_generation_progress(job_id, "收到未知状态 #{status}，继续等待...", stage: 'polling', level: 'warning') if job_id
          attempt += 1
        end
      end

      { success: false, message: '生成超时，请稍后重试' }
    end

    def request_generation_with_retry(args, job_id:)
      last_result = nil

      2.times do |attempt|
        check_cancelled!(job_id)
        label = attempt.zero? ? '正在向 AI 服务提交请求...' : '正在自动重试生成请求（1/1）...'
        update_generation_progress(job_id, label, stage: 'requesting', level: attempt.zero? ? 'info' : 'warning')

        result = with_generation_heartbeat(
          job_id,
          attempt.zero? ? 'AI 服务正在生成图片' : 'AI 服务正在重试生成图片',
          stage: 'requesting',
          interval: 20
        ) do
          @api_manager.generate_image(**args)
        end

        return result if result[:success] || !retryable_generation_failure?(result)

        last_result = result
        update_generation_progress(job_id, "生成请求失败，准备自动重试：#{result[:message]}", stage: 'requesting', level: 'warning')
        sleep_with_cancel(job_id, 2)
      end

      last_result || { success: false, message: '生成请求失败' }
    end

    def retryable_generation_failure?(result)
      code = result[:error_code].to_s
      return false if %w[AUTH_FAILED INVALID_PROMPT MODEL_CHANNEL_UNAVAILABLE UNSUPPORTED CANCELLED].include?(code)

      !result[:message].to_s.match?(/\u5361\u5bc6|\u65e0\u6548|\u8fc7\u671f|401|403/)
    end

    def remote_image_result(url)
      {
        success: true,
        remote_url: url,
        message: '图片已生成，但本地下载失败；可以直接打开远程图片链接'
      }
    end

    # 下载图片
    def download_image(url, job_id: nil)
      check_cancelled!(job_id) if job_id
      return image_base64_from_data_url(url) if url.to_s.start_with?('data:image/')

      uri = URI.parse(url.to_s)
      download_image_uri(uri, job_id: job_id, redirects: 0, original_host: uri.host)
    rescue StandardError => e
      SketchAI.log "[SketchAI] image download failed: #{e.class}: #{e.message}" if defined?(SketchAI)
      nil
    end

    def download_image_uri(uri, job_id:, redirects:, original_host:)
      check_cancelled!(job_id) if job_id
      return nil if redirects > 5

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = (uri.scheme == 'https')
      timeout = download_timeout
      http.open_timeout = timeout
      http.read_timeout = timeout
      http.write_timeout = timeout if http.respond_to?(:write_timeout=)
      http.keep_alive_timeout = 0 if http.respond_to?(:keep_alive_timeout=)

      request = Net::HTTP::Get.new(uri.request_uri)
      download_headers(uri, original_host).each { |key, value| request[key] = value unless value.to_s.empty? }
      response = http.request(request)

      if redirect_response?(response)
        location = response['location'].to_s.strip
        SketchAI.log "[SketchAI] image download redirect: #{response.code} -> #{location}" if defined?(SketchAI)
        return nil if location.empty?

        next_uri = URI.join(uri.to_s, location)
        return download_image_uri(next_uri, job_id: job_id, redirects: redirects + 1, original_host: original_host)
      end

      unless response.code.to_i.between?(200, 299)
        SketchAI.log "[SketchAI] image download HTTP #{response.code}: #{response.body.to_s[0, 500]}" if defined?(SketchAI)
        return nil
      end

      body = response.body.to_s.b
      unless image_binary?(body)
        SketchAI.log "[SketchAI] image download returned non-image: content-type=#{response['content-type']}, body=#{response.body.to_s[0, 300]}" if defined?(SketchAI)
        return nil
      end

      Base64.strict_encode64(body)
    rescue Timeout::Error => e
      SketchAI.log "[SketchAI] image download timeout: #{e.message}" if defined?(SketchAI)
      nil
    end

    def image_base64_from_data_url(value)
      base64 = value.to_s.sub(%r{\Adata:image/[^;]+;base64,}, '')
      valid_image_base64?(base64) ? base64 : nil
    end

    def redirect_response?(response)
      [301, 302, 303, 307, 308].include?(response.code.to_i)
    end

    def download_timeout
      options = @api_manager.respond_to?(:provider_options) ? @api_manager.provider_options : {}
      fallback = @api_manager.respond_to?(:timeout) ? @api_manager.timeout : 60
      seconds = (options['download_timeout'] || fallback || 60).to_i
      [[seconds, 15].max, 300].min
    end

    def download_headers(uri, original_host)
      options = @api_manager.respond_to?(:provider_options) ? @api_manager.provider_options : {}
      headers = { 'Accept' => 'image/*,*/*', 'User-Agent' => "SketchAI-Renderer/#{SketchAI::PLUGIN_VERSION}" }
      custom = options['image_download_headers'] || options['download_headers']
      headers.merge!(custom) if custom.is_a?(Hash)

      if download_auth_enabled?(options) && safe_to_send_download_auth?(uri, original_host, options)
        header = options['download_auth_header'].to_s.strip
        header = options['auth_header'].to_s.strip if header.empty?
        header = 'Authorization' if header.empty?
        scheme = options['download_auth_scheme'].to_s.strip
        scheme = options['auth_scheme'].to_s.strip if scheme.empty?
        scheme = default_download_auth_scheme if scheme.empty?
        token = @api_manager.api_key.to_s.strip.sub(/\A(?:Key|Bearer)\s+/i, '')
        headers[header] = scheme.downcase == 'none' ? token : "#{scheme} #{token}"
      end

      headers
    end

    def download_auth_enabled?(options)
      %w[download_auth image_download_auth].any? { |key| %w[1 true yes on].include?(options[key].to_s.downcase) }
    end

    def safe_to_send_download_auth?(uri, original_host, options)
      return true if %w[1 true yes on].include?(options['download_auth_on_redirect'].to_s.downcase)

      uri.host.to_s.casecmp(original_host.to_s).zero?
    end

    def default_download_auth_scheme
      'Bearer'
    end

    def image_binary?(value)
      value.start_with?("\x89PNG".b, "\xFF\xD8".b, 'GIF8'.b, 'RIFF'.b, 'BM'.b)
    end

    def sleep_with_cancel(job_id, seconds)
      return unless seconds.to_f.positive?

      remaining = seconds.to_f
      while remaining > 0
        check_cancelled!(job_id) if job_id
        slice = [remaining, 0.25].min
        sleep(slice)
        remaining -= slice
      end
    end

    # 生成前校验
    def pre_generate_check
      return { success: false, message: '请先在设置里填写并保存卡密' } unless @api_manager.configured?

      { success: true }
    end

    # 捕获截图
    def capture_screenshot(filepath)
      return { success: true, path: filepath } if filepath && File.exist?(filepath)

      @capture_module.capture
    end

    def controlnet_enabled?
      options = @api_manager.respond_to?(:provider_options) ? @api_manager.provider_options : {}
      value = options['controlnet'] || options['send_controlnet'] || options['use_controlnet']
      %w[1 true yes on].include?(value.to_s.downcase)
    end

    def default_control_weight
      options = @api_manager.respond_to?(:provider_options) ? @api_manager.provider_options : {}
      value = options['control_weight'] || options['controlnet_weight']
      return nil if value.nil? || value.to_s.strip.empty?

      value.to_f
    end

    # 文件转 Base64
    def file_to_base64(filepath)
      return nil unless File.exist?(filepath)

      Base64.strict_encode64(File.binread(filepath))
    end

    # 创建历史记录对象
    def create_history_record(prompt, ref_images, resolution)
      return nil unless @history_manager

      HistoryRecord.new(
        prompt: prompt,
        resolution: resolution,
        reference_images: Array(ref_images).map { |img| img.is_a?(Hash) ? img : img.to_h }
      )
    end

    # 保存历史记录
    def save_history_record(record)
      @history_manager&.add(record)
    end

    def mark_history_failed(record, message)
      return unless record

      record.mark_failed(message)
      save_history_record(record)
    end

    def mark_history_success(record, output_path)
      return unless record

      record.mark_success(output_path)
      save_history_record(record)
    end

    # 保存生成的图片到本地
    def save_generated_image(image_base64, resolution, suffix: '')
      return nil unless image_base64

      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      filename  = "render_#{resolution.gsub('x', '_')}#{suffix}_#{timestamp}.png"
      output_path = File.join(@output_dir, filename)

      decoded = Base64.strict_decode64(image_base64)
      File.binwrite(output_path, decoded)

      output_path
    rescue StandardError => e
      SketchAI.log("保存图片失败: #{e.message}") if defined?(Sketchup)
      nil
    end

    def valid_image_base64?(value)
      return false if value.to_s.strip.empty?

      decoded = Base64.strict_decode64(value.to_s)
      decoded.start_with?("\x89PNG".b, "\xFF\xD8".b, 'GIF8'.b, 'RIFF'.b, 'BM'.b)
    rescue StandardError
      false
    end

    # 从文件名提取分辨率信息
    def extract_resolution_from_path(filepath)
      basename = File.basename(filepath)
      match = basename.match(/(\d+x\d+)/)
      match ? match[1] : nil
    end
  end
end
