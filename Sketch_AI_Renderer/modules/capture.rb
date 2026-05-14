# frozen_string_literal: true

require 'fileutils'

module SketchAI
  # ============================================================================
  # 截图捕获模块 - SketchUp 视图截图与视图同步
  #
  # 功能：
  # - 捕获当前活跃视图截图（不含 UI 界面）
  # - 支持指定输出分辨率与宽高比锁定
  # - 监听相机视角变化，自动更新预览
  # - 支持截图裁剪与手动保存
  # ============================================================================
  class Capture
    # 默认输出分辨率
    DEFAULT_RESOLUTIONS = {
      '1K' => [1024, 1024],
      '2K' => [2048, 2048],
      '4K' => [4096, 4096]
    }.freeze

    # 支持的宽高比
    ASPECT_RATIOS = {
      '1:1' => 1.0,
      '16:9' => 16.0 / 9.0,
      '9:16' => 9.0 / 16.0,
      '4:3' => 4.0 / 3.0,
      '3:4' => 3.0 / 4.0
    }.freeze

    attr_reader :output_dir, :current_resolution, :aspect_ratio_locked, :aspect_ratio

    # --------------------------------------------------------------------------
    # 初始化
    # --------------------------------------------------------------------------
    def initialize(output_dir: nil)
      @output_dir = output_dir || default_output_dir
      @current_resolution = DEFAULT_RESOLUTIONS['1K']
      @aspect_ratio_locked = true
      @aspect_ratio = ASPECT_RATIOS['1:1']
      @view_observer = nil

      FileUtils.mkdir_p(@output_dir)
    end

    # --------------------------------------------------------------------------
    # 公开接口：捕获当前视图
    # --------------------------------------------------------------------------
    # 捕获当前 SketchUp 活跃视图截图
    # 参数：
    #   width:  输出宽度（像素）
    #   height: 输出高度（像素）
    #   filepath: 自定义输出路径（nil 则自动生成）
    # 返回：
    #   { success: true, path: "...", width: 1024, height: 1024 }
    #   或 { success: false, message: "..." }
    def self.capture_current_view(width: nil, height: nil, filepath: nil, aspect_ratio: nil)
      instance.capture(width: width, height: height, filepath: filepath, aspect_ratio: aspect_ratio)
    end

    def self.capture_for_controlnet(width: 1024, height: 1024, filepath: nil)
      instance.capture_for_controlnet(width: width, height: height, filepath: filepath)
    end

    def capture(width: nil, height: nil, filepath: nil, aspect_ratio: nil)
      model = Sketchup.active_model
      return { success: false, message: '没有打开的模型文件' } unless model

      view  = model.active_view
      return { success: false, message: '无法获取视图' } unless view

      # 计算输出尺寸
      target_width, target_height = capture_dimensions(width, height, aspect_ratio)

      # 生成输出路径
      output_path = filepath || generate_output_path(target_width, target_height)

      # 导出视图为图片 - SketchUp 2021 兼容方式
      success = write_view_image(view, output_path, target_width, target_height, aspect_ratio)

      if success && File.exist?(output_path)
        { success: true, path: output_path, width: target_width, height: target_height }
      else
        { success: false, message: '截图导出失败，请检查输出目录权限' }
      end
    rescue StandardError => e
      SketchAI.log "[SketchAI] 截图异常: #{e.message}"
      { success: false, message: "截图异常: #{e.message}" }
    end

    def capture_for_controlnet(width: 1024, height: 1024, filepath: nil)
      model = Sketchup.active_model
      view = model&.active_view

      return { success: false, message: '没有打开的模型文件' } unless model
      return { success: false, message: '无法获取视图' } unless view

      output_path = filepath || generate_controlnet_output_path(width, height)
      original_style = model.styles.selected_style if model.respond_to?(:styles) && model.styles
      original_options = snapshot_rendering_options(model)

      begin
        apply_controlnet_lineart_mode(model)
        view.invalidate if view.respond_to?(:invalidate)
        sleep 0.05

        success = write_view_image(view, output_path, width, height, nil)
        if success && File.exist?(output_path)
          { success: true, path: output_path, width: width, height: height }
        else
          { success: false, message: '线稿截图导出失败，请检查输出目录权限' }
        end
      rescue StandardError => e
        SketchAI.log "[SketchAI] 线稿截图异常: #{e.message}"
        { success: false, message: "线稿截图异常: #{e.message}" }
      ensure
        restore_rendering_options(model, original_options)
        restore_selected_style(model, original_style)
        view.invalidate if view.respond_to?(:invalidate)
      end
    end

    # --------------------------------------------------------------------------
    # 分辨率管理
    # --------------------------------------------------------------------------
    def set_resolution(label)
      res = DEFAULT_RESOLUTIONS[label]
      return false unless res

      @current_resolution = res.dup
      apply_aspect_ratio_constraint
      true
    end

    def set_custom_resolution(width, height)
      @current_resolution = [width.to_i, height.to_i]
      @aspect_ratio_locked = false
      true
    end

    # --------------------------------------------------------------------------
    # 宽高比锁定
    # --------------------------------------------------------------------------
    def lock_aspect_ratio(ratio_label)
      ratio = ASPECT_RATIOS[ratio_label]
      return false unless ratio

      @aspect_ratio = ratio
      @aspect_ratio_locked = true
      apply_aspect_ratio_constraint
      true
    end

    def unlock_aspect_ratio
      @aspect_ratio_locked = false
    end

    # --------------------------------------------------------------------------
    # 视图同步监听 - 使用 SketchUp Tool 监听相机变化
    # --------------------------------------------------------------------------
    def start_view_sync(callback = nil)
      return false if @view_observer

      @view_observer = ViewSyncTool.new(callback)
      Sketchup.active_model.tools.add_tool(@view_observer)
      true
    end

    def stop_view_sync
      return unless @view_observer

      Sketchup.active_model.tools.remove_tool(@view_observer)
      @view_observer = nil
    end

    # --------------------------------------------------------------------------
    # 视图同步 Tool - 监听相机变化事件
    # --------------------------------------------------------------------------
    class ViewSyncTool
      def initialize(callback = nil)
        @callback = callback
        @last_camera = nil
        @debounce_timer = nil
      end

      def activate
        @last_camera = current_camera_state
      end

      def deactivate
        @debounce_timer = nil
      end

      def onMouseMove(_flags, _x, _y, _view)
        check_camera_change
        nil
      end

      def onKeyDown(_key, _repeat, _flags)
        check_camera_change
        nil
      end

      def onLButtonDown(_flags, _x, _y, _view)
        check_camera_change
        nil
      end

      def onMouseWheel(_flags, _x, _y, _view)
        check_camera_change
        nil
      end

      private

      def current_camera_state
        camera = Sketchup.active_model.active_view.camera
        return nil unless camera

        {
          eye: camera.eye.to_s,
          target: camera.target.to_s,
          focal_length: camera.focal_length
        }
      end

      def check_camera_change
        return unless @callback

        current = current_camera_state
        return unless current

        if @last_camera &&
           @last_camera[:eye] == current[:eye] &&
           @last_camera[:target] == current[:target]
          return
        end

        @last_camera = current
        debounce_notify
      end

      def debounce_notify
        UI.stop_timer(@debounce_timer) if @debounce_timer

        @debounce_timer = UI.start_timer(0.3, false) do
          @callback.call
        end
      end
    end

    # --------------------------------------------------------------------------
    # 截图裁剪（简化版：导出时指定视口区域）
    # --------------------------------------------------------------------------
    def capture_with_crop(x, y, width, height)
      # SketchUp 不直接支持裁剪导出，此处先全屏截图再标记裁剪区域
      # 实际裁剪可由 UI 层或外部库（如 RMagick）处理
      result = capture
      return result unless result[:success]

      {
        success: true,
        path: result[:path],
        crop_region: { x: x, y: y, width: width, height: height }
      }
    end

    # --------------------------------------------------------------------------
    # 手动保存截图到用户指定目录
    # --------------------------------------------------------------------------
    def save_to(filepath)
      result = capture
      return result unless result[:success]

      FileUtils.cp(result[:path], filepath)
      { success: true, path: filepath }
    end

    # --------------------------------------------------------------------------
    # 获取当前预览图路径（最近一次截图）
    # --------------------------------------------------------------------------
    def last_capture_path
      return nil unless File.exist?(@output_dir)

      # 按修改时间排序，返回最新的 jpg/png 文件
      files = Dir.glob(File.join(@output_dir, 'capture_*.{jpg,png}'))
      files.sort_by { |f| File.mtime(f) }.last
    end

    private

    # 默认输出目录（用户 Home 目录下）
    def default_output_dir
      base = ENV['USERPROFILE'] || ENV['HOME'] || '.'
      File.join(base, 'SketchAI_Renderer', 'captures')
    end

    # 自动生成带时间戳的文件名
    def generate_output_path(width, height)
      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      File.join(@output_dir, "capture_#{width}x#{height}_#{timestamp}.jpg")
    end

    # 根据锁定的宽高比调整分辨率
    def apply_aspect_ratio_constraint
      return unless @aspect_ratio_locked

      width = @current_resolution[0]
      @current_resolution[1] = (width / @aspect_ratio).round
    end

    def generate_controlnet_output_path(width, height)
      timestamp = Time.now.strftime('%Y%m%d_%H%M%S')
      File.join(@output_dir, "lineart_#{width}x#{height}_#{timestamp}.png")
    end

    def snapshot_rendering_options(model)
      options = model.rendering_options
      keys = %w[
        RenderMode BackgroundColor DrawGround DrawSky EdgeColorMode
        DrawLineEnds Profiles DisplayColorInShadedMode ApplyPhotoTexture Transparency
      ]

      keys.each_with_object({}) do |key, memo|
        memo[key] = options[key]
      rescue StandardError
        nil
      end
    end

    def apply_controlnet_lineart_mode(model)
      options = model.rendering_options
      white = Sketchup::Color.new(255, 255, 255)

      set_rendering_option(options, 'RenderMode', 1)
      set_rendering_option(options, 'BackgroundColor', white)
      set_rendering_option(options, 'DrawGround', false)
      set_rendering_option(options, 'DrawSky', false)
      set_rendering_option(options, 'EdgeColorMode', 0)
      set_rendering_option(options, 'DrawLineEnds', false)
      set_rendering_option(options, 'Profiles', false)
      set_rendering_option(options, 'DisplayColorInShadedMode', false)
      set_rendering_option(options, 'ApplyPhotoTexture', false)
      set_rendering_option(options, 'Transparency', false)
    end

    def restore_rendering_options(model, snapshot)
      return unless model && snapshot

      options = model.rendering_options
      snapshot.each { |key, value| set_rendering_option(options, key, value) }
    end

    def set_rendering_option(options, key, value)
      options[key] = value
    rescue StandardError
      nil
    end

    def restore_selected_style(model, style)
      return unless style && model.respond_to?(:styles) && model.styles

      model.styles.selected_style = style
    rescue StandardError
      nil
    end

    def capture_dimensions(width, height, aspect_ratio_label)
      target_width = (width || @current_resolution[0]).to_i
      ratio = ASPECT_RATIOS[aspect_ratio_label.to_s] || @aspect_ratio
      target_height = height ? height.to_i : (target_width / ratio).round
      [target_width, [target_height, 1].max]
    end

    def write_view_image(view, output_path, width, height, _aspect_ratio_label)
      options = {
        filename: output_path,
        width: width,
        height: height,
        antialias: true,
        compression: 0.9
      }
      view.write_image(options)
    rescue TypeError
      view.write_image(output_path)
    end
  end
end
