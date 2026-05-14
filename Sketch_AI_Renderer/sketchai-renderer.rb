# frozen_string_literal: true

# ============================================================================
# SketchAI Renderer - SketchUp AI 渲染插件入口文件
#
# 功能：通过官方代理将 SketchUp 3D 模型视图生成写实效果图
# 版本：v1.0.2
# 兼容：SketchUp 2018-2026 (Windows / macOS)
# ============================================================================

# 防止重复加载
return if defined?(SketchAI)

module SketchAI
  PLUGIN_NAME    = 'SketchAI Renderer'
  PLUGIN_VERSION = '1.0.2'
  PLUGIN_ID      = 'com.sketchai.renderer'

  # 插件根目录（入口文件所在目录）
  ROOT_DIR = File.dirname(__FILE__).freeze

  # 依赖的子目录
  LIB_DIR     = File.join(ROOT_DIR, 'lib').freeze
  MODULES_DIR = File.join(ROOT_DIR, 'modules').freeze
  UI_DIR      = File.join(ROOT_DIR, 'ui').freeze
  UTILS_DIR   = File.join(ROOT_DIR, 'utils').freeze
  ASSETS_DIR  = File.join(ROOT_DIR, 'assets').freeze

  # 管理器实例（全局单例）
  @config_store     = nil
  @api_manager      = nil
  @capture_module   = nil
  @prompt_manager   = nil
  @reference_manager = nil
  @history_manager  = nil
  @image_generator  = nil
  @settings         = nil

  @load_errors = []

  class << self
    attr_reader :loaded, :load_errors,
                :config_store, :api_manager,
                :capture_module, :prompt_manager, :reference_manager,
                :history_manager, :image_generator, :settings

    # --------------------------------------------------------------------------
    # 兼容日志输出：SketchUp 2021 没有 Sketchup.log
    # --------------------------------------------------------------------------
    def log(message)
      text = message.to_s
      write_log_file(text)

      if defined?(Sketchup) && Sketchup.respond_to?(:log)
        Sketchup.log(text)
      elsif defined?(STDOUT) && STDOUT
        STDOUT.puts(text)
      else
        warn(text)
      end
    rescue StandardError
      warn(text)
    end

    def write_log_file(text)
      root = File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'logs')
      FileUtils.mkdir_p(root)
      path = File.join(root, 'sketchai.log')
      File.open(path, 'a:UTF-8') do |file|
        file.puts("[#{Time.now.strftime('%Y-%m-%d %H:%M:%S')}] #{text}")
      end
    rescue StandardError
      nil
    end

    # --------------------------------------------------------------------------
    # 主入口：SketchUp 启动时自动调用
    # --------------------------------------------------------------------------
    def bootstrap
      return if @loaded

      SketchAI.log "========== SketchAI Renderer v#{PLUGIN_VERSION} 启动 =========="

      # 1. 添加 SketchUp 插件信息
      register_extension

      # 2. 按依赖顺序加载所有文件
      load_dependencies

      # 3. 初始化所有管理器实例
      initialize_managers

      # 4. 注册 UI（菜单栏 + 工具栏 + 面板）
      register_ui

      # 5. 标记加载成功
      @loaded = true

      Sketchup.status_text = "#{PLUGIN_NAME} v#{PLUGIN_VERSION} 已加载"
      SketchAI.log '========== SketchAI 加载完成 =========='
    rescue StandardError => e
      @load_errors << e
      SketchAI.log "[SketchAI] 加载异常: #{e.message}"
      SketchAI.log "[SketchAI] #{e.backtrace.join("\n")}"
      handle_fatal_error(e)
    end

    # --------------------------------------------------------------------------
    # 注册 SketchUp Extension 信息
    # --------------------------------------------------------------------------
    def register_extension
      ext = SketchupExtension.new(
        PLUGIN_NAME,
        File.join(ROOT_DIR, 'sketchai-renderer.rb')
      )
      ext.description     = 'AI 驱动的 SketchUp 写实效果图生成器，通过官方代理将 3D 模型视图快速渲染为高质量效果图。'
      ext.version         = PLUGIN_VERSION
      ext.creator         = 'SketchAI Team'
      ext.copyright       = '2024 SketchAI'
      ext.has_progress_bar = false if ext.respond_to?(:has_progress_bar=)

      # extension_id 仅 SketchUp 2022+ 支持
      ext.extension_id = PLUGIN_ID if ext.respond_to?(:extension_id=)

      # 注册并设为默认启用
      Sketchup.register_extension(ext, true)
    end

    # --------------------------------------------------------------------------
    # 按依赖顺序加载所有模块文件
    # --------------------------------------------------------------------------
    def load_dependencies
      # 加载顺序很重要：工具类 -> 数据结构 -> 业务模块 -> UI

      base_dir = ROOT_DIR

      # --- 工具类（无外部依赖） ---
      require_safe File.join(base_dir, 'utils', 'logger.rb')
      require_safe File.join(base_dir, 'utils', 'encryption.rb')
      require_safe File.join(base_dir, 'utils', 'file_helper.rb')
      require_safe File.join(base_dir, 'utils', 'ui_helper.rb')
      require_safe File.join(base_dir, 'utils', 'error_handler.rb')

      # --- 数据结构 ---
      require_safe File.join(base_dir, 'lib', 'structures.rb')

      # --- 业务模块（依赖工具类和数据结构） ---
      require_safe File.join(base_dir, 'modules', 'settings.rb')
      require_safe File.join(base_dir, 'modules', 'providers', 'base_provider.rb')
      require_safe File.join(base_dir, 'modules', 'providers', 'openai_compatible_provider.rb')
      require_safe File.join(base_dir, 'modules', 'api_manager.rb')
      require_safe File.join(base_dir, 'modules', 'capture.rb')
      require_safe File.join(base_dir, 'modules', 'prompt_manager.rb')
      require_safe File.join(base_dir, 'modules', 'reference_image.rb')
      require_safe File.join(base_dir, 'modules', 'history.rb')
      require_safe File.join(base_dir, 'modules', 'image_generator.rb')

      # --- UI 组件（依赖所有模块） ---
      require_safe File.join(base_dir, 'ui', 'main_panel.rb')
      require_safe File.join(base_dir, 'ui', 'capture_section.rb')
      require_safe File.join(base_dir, 'ui', 'settings_section.rb')
      require_safe File.join(base_dir, 'ui', 'history_section.rb')

      SketchAI.log '[SketchAI] 所有模块加载完成' if defined?(Sketchup)
    rescue StandardError => e
      SketchAI.log "[SketchAI] 加载模块失败: #{e.message}" if defined?(Sketchup)
      raise
    end

    # --------------------------------------------------------------------------
    # 初始化所有管理器实例
    # --------------------------------------------------------------------------
    def initialize_managers
      @config_store     = ConfigStore.new
      @settings         = Settings.new(config_store: @config_store)
      @api_manager      = ApiManager.new(config_store: @config_store)
      @capture_module   = Capture.new
      @prompt_manager   = PromptManager.new
      @reference_manager = ReferenceImageManager.new
      @history_manager  = HistoryManager.new
      @image_generator  = ImageGenerator.new(
        api_manager: @api_manager,
        capture_module: @capture_module,
        prompt_manager: @prompt_manager,
        reference_manager: @reference_manager,
        history_manager: @history_manager
      )
    end

    # --------------------------------------------------------------------------
    # 注册菜单栏和工具栏
    # --------------------------------------------------------------------------
    def register_ui
      # --- 菜单栏 ---
      # 方式1：尝试在 Extensions 菜单下创建子菜单
      menu = nil
      begin
        ext = UI.menu('Extensions')
        menu = ext.add_submenu(PLUGIN_NAME) if ext
      rescue StandardError
      end

      # 方式2：尝试中文版扩展菜单
      unless menu
        begin
          ext = UI.menu('扩展')
          menu = ext.add_submenu(PLUGIN_NAME) if ext
        rescue StandardError
        end
      end

      # 方式3：创建独立顶级菜单
      unless menu
        begin
          menu = UI.add_submenu(PLUGIN_NAME)
        rescue StandardError
        end
      end

      # 添加菜单项
      if menu
        menu.add_item('打开主面板') { show_main_panel }
        menu.add_separator
        menu.add_item('快速截图') { Capture.capture_current_view }
        menu.add_item('重新生成') { @image_generator&.regenerate_last }
        menu.add_item('查看历史记录') { show_history_panel }
        menu.add_separator
        menu.add_item('设置') { show_settings_panel }
        menu.add_item('关于') { show_about_dialog }
        SketchAI.log '[SketchAI] 菜单注册成功，方式: submenu'
      else
        # 最后手段：直接在 Extensions 菜单下添加独立项
        begin
          ext = UI.menu('Extensions') || UI.menu('扩展')
          if ext
            ext.add_item("#{PLUGIN_NAME} - 打开主面板") { show_main_panel }
            ext.add_item("#{PLUGIN_NAME} - 设置") { show_settings_panel }
            ext.add_item("#{PLUGIN_NAME} - 关于") { show_about_dialog }
            SketchAI.log '[SketchAI] 菜单注册成功，方式: direct items'
          else
            SketchAI.log '[SketchAI] 菜单注册完全失败'
          end
        rescue StandardError => e
          SketchAI.log "[SketchAI] 备用菜单注册失败: #{e.message}"
        end
      end

      # --- 工具栏 ---
      create_toolbar
    end

    # --------------------------------------------------------------------------
    # 显示主面板
    # --------------------------------------------------------------------------
    def show_main_panel
      return unless @loaded

      @main_panel = MainPanel.show(
        config_store: @config_store,
        api_manager: @api_manager,
        capture_module: @capture_module,
        prompt_manager: @prompt_manager,
        reference_manager: @reference_manager,
        history_manager: @history_manager,
        image_generator: @image_generator,
        settings: @settings
      )
    end

    # --------------------------------------------------------------------------
    # 显示设置面板
    # --------------------------------------------------------------------------
    def show_settings_panel
      return unless @loaded

      @settings_panel = SettingsPanel.show(
        config_store: @config_store,
        api_manager: @api_manager,
        settings: @settings
      )
    end

    # --------------------------------------------------------------------------
    # 创建工具栏
    # --------------------------------------------------------------------------
    def create_toolbar
      toolbar = UI.toolbar(PLUGIN_NAME)

      main_cmd = UI::Command.new(PLUGIN_NAME) { show_main_panel }
      main_cmd.tooltip = '打开 SketchAI Renderer'
      main_cmd.status_bar_text = '打开 SketchAI Renderer 主面板'
      main_cmd.small_icon = icon_path('main_small.png')
      main_cmd.large_icon = icon_path('main_large.png')
      toolbar.add_item(main_cmd)

      capture_cmd = UI::Command.new('快速截图') { @capture_module&.capture }
      capture_cmd.tooltip = '快速截图'
      capture_cmd.status_bar_text = '捕获当前 SketchUp 视图'
      capture_cmd.small_icon = icon_path('capture_small.png')
      capture_cmd.large_icon = icon_path('capture_large.png')
      toolbar.add_item(capture_cmd)

      settings_cmd = UI::Command.new('设置') { show_settings_panel }
      settings_cmd.tooltip = '打开设置'
      settings_cmd.status_bar_text = '配置卡密和插件设置'
      settings_cmd.small_icon = icon_path('settings_small.png')
      settings_cmd.large_icon = icon_path('settings_large.png')
      toolbar.add_item(settings_cmd)

      toolbar.restore if toolbar.respond_to?(:restore)
    end

    # --------------------------------------------------------------------------
    # 显示历史记录面板
    # --------------------------------------------------------------------------
    def show_history_panel
      return unless @loaded

      @history_panel = HistorySection.show(
        history_manager: @history_manager,
        image_generator: @image_generator
      )
    end

    # --------------------------------------------------------------------------
    # 显示关于对话框
    # --------------------------------------------------------------------------
    def show_about_dialog
      show_messagebox(
        "#{PLUGIN_NAME}\n" \
        "版本: #{PLUGIN_VERSION}\n" \
        "ID: #{PLUGIN_ID}\n\n" \
        "AI 驱动的 SketchUp 写实效果图生成器\n" \
        "\u901a\u8fc7\u5b98\u65b9\u4ee3\u7406\u5feb\u901f\u751f\u6210\u9ad8\u8d28\u91cf\u6e32\u67d3\u56fe\n\n" \
        '© 2024 SketchAI Team',
        "关于 #{PLUGIN_NAME}"
      )
    end

    # --------------------------------------------------------------------------
    # 安全加载单个文件，收集错误但不中断整体加载
    # --------------------------------------------------------------------------
    def require_safe(path)
      require path
    rescue LoadError => e
      msg = "无法加载 #{File.basename(path)}: #{e.message}"
      @load_errors << msg
      SketchAI.log "[SketchAI] #{msg}"
      warn "[SketchAI] #{msg}"
    rescue StandardError => e
      msg = "#{File.basename(path)} 加载异常: #{e.message}"
      @load_errors << msg
      SketchAI.log "[SketchAI] #{msg}"
      warn "[SketchAI] #{msg}"
    end

    # --------------------------------------------------------------------------
    # 致命错误处理：弹窗提示用户
    # --------------------------------------------------------------------------
    def handle_fatal_error(error)
      message = "#{PLUGIN_NAME} 加载失败！\n\n" \
                "错误信息: #{error.message}\n" \
                "文件: #{error.backtrace.first}\n\n" \
                "请尝试以下解决方法：\n" \
                "1. 重启 SketchUp\n" \
                "2. 检查插件文件是否完整\n" \
                '3. 联系技术支持'

      show_messagebox(message, "#{PLUGIN_NAME} - 加载错误")

      # 记录到 SketchUp 日志
      SketchAI.log "SketchAI Renderer 加载失败: #{error.message}"
      SketchAI.log error.backtrace.join("\n")
    end

    # --------------------------------------------------------------------------
    # 辅助方法：图标文件路径
    # --------------------------------------------------------------------------
    def icon_path(filename)
      File.join(ASSETS_DIR, 'icons', filename)
    end

    def show_messagebox(message, title = PLUGIN_NAME)
      if defined?(UI::MB_OK)
        UI.messagebox(message, UI::MB_OK, title)
      else
        UI.messagebox(message)
      end
    end
  end # class << self
end # module SketchAI

# ============================================================================
# 启动插件
# ============================================================================
if Sketchup.respond_to?(:defer_load)
  Sketchup.defer_load { SketchAI.bootstrap }
else
  SketchAI.bootstrap
end
