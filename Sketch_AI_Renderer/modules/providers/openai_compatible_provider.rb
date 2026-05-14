# frozen_string_literal: true

module SketchAI
  module Providers
    # Covers most OpenAI-style image APIs that accept JSON and return data[0].url
    # or data[0].b64_json. Providers with special multipart rules can use
    # CustomHttpProvider instead.
    class OpenAICompatibleProvider < BaseProvider
      DEFAULT_BASE_URL = 'https://api.openai.com'
      DEFAULT_ENDPOINT = '/v1/images/generations'

      def verify_key(api_key_override = nil)
        key = api_key_override.to_s.strip.empty? ? api_key : api_key_override.to_s.strip
        return { success: false, message: 'API key is empty', status: nil } if key.empty?

        # Many OpenAI-compatible services expose /v1/models.
        response = request_json('GET', join_url(provider_base_url, options['verify_endpoint'] || '/v1/models'), nil,
                                headers: auth_headers(key))
        payload = parse_json(response.body)
        return { success: true, message: 'API key is valid', status: 200, payload: payload } if response.code.to_i.between?(200, 299)

        http_error(response, payload).merge(status: response.code.to_i)
      rescue StandardError => e
        network_error_result(e, 'Verification request').merge(status: nil)
      end

      def generate_image(prompt:, negative_prompt: nil, image_base64: nil, reference_images: [], resolution: '1024x1024', aspect_ratio: '1:1',
                         lineart_base64: nil, control_weight: nil)
        images = image_inputs(image_base64, reference_images)
        last_error = nil

        candidate_models.each do |candidate_model|
          request_bodies(
            prompt: prompt,
            negative_prompt: negative_prompt,
            resolution: resolution,
            aspect_ratio: aspect_ratio,
            images: images,
            model_name: candidate_model,
            lineart_base64: lineart_base64,
            control_weight: control_weight
          ).each do |body_info|
            body = body_info[:body]
            mode = body_info[:mode]
            SketchAI.log("[SketchAI API] image mode: #{mode}") if defined?(SketchAI)

            response = request_json('POST', join_url(provider_base_url, endpoint), body,
                                    headers: auth_headers)
            payload = parse_json(response.body)
            if response.code.to_i.between?(200, 299)
              return api_payload_error(payload) if api_success_false?(payload)

              return success_from_payload(payload)
            end

            last_error = http_error(response, payload)
            break unless retry_next_image_mode?(response, last_error, images)
          end
          break unless last_error && last_error[:error_code] == 'MODEL_CHANNEL_UNAVAILABLE'

          SketchAI.log('[SketchAI API] AI service unavailable, retrying fallback') if defined?(SketchAI)
        end

        last_error || { success: false, message: 'AI 服务暂时不可用，请稍后重试或联系管理员', error_code: 'MODEL_CHANNEL_UNAVAILABLE' }
      rescue Timeout::Error
        { success: false, message: 'Generation request timed out', error_code: 'TIMEOUT' }
      rescue StandardError => e
        network_error_result(e, 'Generation request')
      end

      protected

      def default_model
        'gpt-image-1'
      end

      private

      def provider_base_url
        value = base_url
        value.empty? ? DEFAULT_BASE_URL : value
      end

      def endpoint
        options['generate_endpoint'].to_s.strip.empty? ? DEFAULT_ENDPOINT : options['generate_endpoint']
      end

      def auth_headers(key = api_key)
        { 'Authorization' => "Bearer #{key}" }
      end

      def request_bodies(prompt:, negative_prompt:, resolution:, aspect_ratio:, images:, model_name:, lineart_base64: nil, control_weight: nil)
        image_input_modes(images, model_name).map do |mode|
          {
            mode: mode,
            body: generation_body(
              prompt: prompt,
              negative_prompt: negative_prompt,
              resolution: resolution,
              aspect_ratio: aspect_ratio,
              images: images,
              model_name: model_name,
              image_input_mode: mode,
              lineart_base64: lineart_base64,
              control_weight: control_weight
            )
          }
        end
      end

      def generation_body(prompt:, negative_prompt:, resolution:, aspect_ratio:, images:, model_name:, image_input_mode: nil,
                          lineart_base64: nil, control_weight: nil)
        body = {
          model: model_name,
          prompt: prompt.to_s,
          n: (options['num_images'] || 1).to_i,
          size: normalize_size(resolution, aspect_ratio, model_name)
        }
        body[:negative_prompt] = negative_prompt.to_s unless negative_prompt.to_s.strip.empty?
        response_format = configured_response_format(model_name)
        body[:response_format] = response_format unless response_format.empty?
        body[:aspect_ratio] = aspect_ratio if truthy_option?('send_aspect_ratio')
        apply_image_inputs(body, images, image_input_mode) unless images.empty?
        apply_controlnet_inputs(body, lineart_base64, control_weight)
        body
      end

      def apply_controlnet_inputs(body, lineart_base64, control_weight)
        return if lineart_base64.to_s.strip.empty?

        field = options['control_image_field'].to_s.strip
        field = 'control_image' if field.empty?
        body[field.to_sym] = control_image_value(lineart_base64)
        body[(options['control_weight_field'].to_s.strip.empty? ? 'control_weight' : options['control_weight_field']).to_sym] = control_weight.to_f unless control_weight.nil?
        body[:control_type] = options['control_type'] if options['control_type']
      end

      def control_image_value(lineart_base64)
        return lineart_base64.to_s if truthy_option?('raw_control_image')

        image_data_url(lineart_base64)
      end

      def apply_image_inputs(body, images, mode)
        data_urls = images.map { |image| image_data_url(image) }
        raw_images = images.map(&:to_s)
        case mode.to_s
        when 'data_url_images'
          body[:images] = data_urls
        when 'data_url_input_image'
          body[:input_image] = data_urls.first
        when 'raw_base64_image'
          body[:image] = raw_images.first
        when 'raw_base64_images'
          body[:images] = raw_images
        when 'messages_image_url'
          prompt = body.delete(:prompt)
          body[:messages] = [
            {
              role: 'user',
              content: [
                { type: 'text', text: prompt.to_s },
                { type: 'image_url', image_url: { url: data_urls.first } }
              ]
            }
          ]
        else
          body[:image] = data_urls.first
        end
      end

      def candidate_models
        values = [model] + Array(options['fallback_models'])
        values.map { |item| item.to_s.strip }.reject(&:empty?).uniq
      end

      def normalize_size(resolution, aspect_ratio = '1:1', model_name = nil)
        forced = options['force_size'].to_s.strip
        return forced unless forced.empty?

        value = resolution.to_s
        base = if gpt_image_two?(model_name) && truthy_or_default?('gpt_image_2_safe_size', true)
                 1024
               else
                 case value
                 when '', '1K', '1024x1024' then 1024
                 when '2K', '2048x2048' then 2048
                 when '4K', '4096x4096' then 4096
                 else
                   return value
                 end
               end

        width, height = dimensions_for_aspect(base, aspect_ratio)
        "#{width}x#{height}"
      end

      def dimensions_for_aspect(base, aspect_ratio)
        case aspect_ratio.to_s
        when '16:9' then [base, (base * 9.0 / 16).round]
        when '9:16' then [(base * 9.0 / 16).round, base]
        when '4:3' then [base, (base * 3.0 / 4).round]
        when '3:4' then [(base * 3.0 / 4).round, base]
        else [base, base]
        end
      end

      def truthy_option?(name)
        %w[1 true yes on].include?(options[name].to_s.downcase)
      end

      def truthy_or_default?(name, default)
        return default unless options.key?(name)

        truthy_option?(name)
      end

      def configured_response_format(model_name)
        return options['response_format'].to_s.strip if options.key?('response_format')
        return '' if gpt_image_two?(model_name)

        'b64_json'
      end

      def image_input_modes(images, model_name)
        return [:text_only] if images.empty?

        configured = options['image_input_mode'].to_s.strip
        return configured.split(',').map { |item| item.strip.to_sym }.reject { |item| item.to_s.empty? } unless configured.empty?
        return %i[data_url_image data_url_images data_url_input_image raw_base64_image messages_image_url] if gpt_image_two?(model_name)

        [:raw_base64_image]
      end

      def retry_next_image_mode?(response, error, images)
        return false if images.empty?
        return false if error && error[:error_code] == 'MODEL_CHANNEL_UNAVAILABLE'

        [400, 415, 422].include?(response.code.to_i)
      end

      def image_data_url(value)
        text = value.to_s
        return text if text.start_with?('data:image/')
        return text if text.start_with?('http://', 'https://')

        "data:image/png;base64,#{text}"
      end

      def gpt_image_two?(model_name)
        model_name.to_s.downcase.include?('gpt-image-2')
      end
    end
  end
end
