#!/usr/bin/env ruby
# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'json'
require 'optparse'
require 'logger'

class HNCompanyExtractor
  BASE_URL = 'https://hacker-news.firebaseio.com/v0'
  
  def initialize(options = {})
    @logger = Logger.new(STDOUT)
    @logger.level = options[:debug] ? Logger::DEBUG : Logger::INFO
    @attio_script = File.expand_path('~/.claude/custom_tools_src/find_attio_company.rb')
    @validate_script = File.expand_path('~/.claude/custom_tools_src/validate_and_add_company.rb')
    @companies_found = []
    @companies_added = []
    @companies_existing = []
  end

  def extract_companies_from_url(hn_url)
    @logger.info "Processing HN URL: #{hn_url}"
    
    # Extract item ID from HN URL
    item_id = extract_item_id(hn_url)
    return unless item_id

    # Fetch job posts
    job_posts = fetch_job_posts(item_id)
    @logger.info "Found #{job_posts.length} job posts"

    # Process each job post
    job_posts.each_with_index do |post, index|
      @logger.debug "Processing post #{index + 1}/#{job_posts.length}"
      process_job_post(post)
    end

    print_summary
  end

  private

  def extract_item_id(url)
    match = url.match(/id=(\d+)/)
    if match
      match[1]
    else
      @logger.error "Could not extract item ID from URL: #{url}"
      nil
    end
  end

  def fetch_job_posts(item_id)
    @logger.info "Fetching job posts for item ID: #{item_id}"
    
    # Get the main post
    item_url = "#{BASE_URL}/item/#{item_id}.json"
    response = make_request(item_url)
    return [] unless response

    main_post = JSON.parse(response.body)
    return [] unless main_post['kids']

    # Fetch all child posts (job postings)
    job_posts = []
    main_post['kids'].each do |kid_id|
      post = fetch_post(kid_id)
      if post && post['text'] && !post['deleted']
        job_posts << post
      end
    end

    job_posts
  end

  def fetch_post(post_id)
    url = "#{BASE_URL}/item/#{post_id}.json"
    response = make_request(url)
    return nil unless response

    JSON.parse(response.body)
  rescue JSON::ParserError => e
    @logger.error "Failed to parse JSON for post #{post_id}: #{e.message}"
    nil
  end

  def make_request(url)
    uri = URI(url)
    Net::HTTP.get_response(uri)
  rescue StandardError => e
    @logger.error "HTTP request failed for #{url}: #{e.message}"
    nil
  end

  def process_job_post(post)
    text = post['text']
    return unless text

    # Extract company information
    company_info = extract_company_info(text)
    return unless company_info

    @companies_found << company_info
    @logger.info "Found company: #{company_info[:name]} #{company_info[:url] ? "(#{company_info[:url]})" : "(no URL)"}"

    # Check if company exists in Attio
    if company_info[:url]
      check_and_add_company(company_info)
    else
      # Try to find URL via web search
      url = search_for_company_url(company_info[:name])
      if url
        company_info[:url] = url
        company_info[:url_source] = 'web_search'
        check_and_add_company(company_info)
      else
        @logger.warn "Could not find URL for company: #{company_info[:name]}"
      end
    end
  end

  def extract_company_info(text)
    # Remove HTML tags
    clean_text = text.gsub(/<[^>]+>/, ' ').gsub(/&[^;]+;/, ' ')
    
    # Split into lines and get first few lines where company name usually appears
    lines = clean_text.split(/\n/).map(&:strip).reject(&:empty?)
    return nil if lines.empty?

    # Extract company name (usually first line or first part of first line)
    company_name = extract_company_name(lines)
    return nil unless company_name

    # Extract URL if present
    url = extract_url(clean_text)

    {
      name: company_name,
      url: url,
      raw_text: clean_text,
      url_source: url ? 'job_post' : nil
    }
  end

  def extract_company_name(lines)
    first_line = lines.first
    
    # Common patterns for company names
    patterns = [
      /^([A-Z][A-Za-z0-9\s&\.]{2,50}?)(?:\s*[-|:]|\s*\()/,  # Company Name - or Company Name:
      /^([A-Z][A-Za-z0-9\s&\.]{2,50}?)(?:\s+is\s+)/,        # Company Name is
      /^([A-Z][A-Za-z0-9\s&\.]{2,50}?)(?:\s+\w+ing\s+)/,    # Company Name hiring
      /^([A-Z][A-Za-z0-9\s&\.]{2,50})$/                      # Just the company name
    ]

    patterns.each do |pattern|
      match = first_line.match(pattern)
      if match
        name = match[1].strip
        # Filter out common false positives
        next if name.match?(/^(Remote|Full.time|Part.time|Contract|Hiring|Looking|We|Job|Position|Role)$/i)
        next if name.length < 2 || name.length > 50
        return name
      end
    end

    # Fallback: take first 1-3 words if they look like a company name
    words = first_line.split(/\s+/)
    if words.length >= 1 && words.first.match?(/^[A-Z]/)
      candidate = words.first(3).join(' ')
      return candidate if candidate.length >= 2 && candidate.length <= 50
    end

    nil
  end

  def extract_url(text)
    # Look for URLs in various formats
    url_patterns = [
      /https?:\/\/[^\s<>"{}|\\^`\[\]]+/,
      /www\.[^\s<>"{}|\\^`\[\]]+/,
      /[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]*\.[a-zA-Z]{2,}/
    ]

    url_patterns.each do |pattern|
      match = text.match(pattern)
      if match
        url = match[0]
        # Clean up common URL artifacts
        url = url.gsub(/[.,;!?]+$/, '') # Remove trailing punctuation
        url = "https://#{url}" unless url.start_with?('http')
        return url if valid_url?(url)
      end
    end

    nil
  end

  def valid_url?(url)
    uri = URI.parse(url)
    uri.host && uri.host.include?('.') && !uri.host.match?(/\.(png|jpg|jpeg|gif|pdf)$/i)
  rescue URI::InvalidURIError
    false
  end

  def search_for_company_url(company_name)
    @logger.debug "Searching for URL for company: #{company_name}"
    
    begin
      # Use Ruby to call Claude Code's WebSearch tool
      search_query = "#{company_name} company website"
      
      # Create a temporary script to use Claude's web search
      temp_script = "/tmp/web_search_#{Process.pid}.rb"
      
      script_content = <<~RUBY
        #!/usr/bin/env ruby
        require 'net/http'
        require 'json'
        require 'uri'
        
        # Simple web search using DuckDuckGo instant answers API
        def search_company_url(company_name)
          query = "\#{company_name} company"
          encoded_query = URI.encode_www_form_component(query)
          url = "https://api.duckduckgo.com/?q=\#{encoded_query}&format=json&no_redirect=1"
          
          uri = URI(url)
          response = Net::HTTP.get_response(uri)
          
          if response.code == '200'
            data = JSON.parse(response.body)
            
            # Check Abstract URL
            if data['AbstractURL'] && !data['AbstractURL'].empty?
              return data['AbstractURL']
            end
            
            # Check Answer
            if data['Answer'] && data['Answer'].match?(/https?:\\/\\/[^\\s]+/)
              url_match = data['Answer'].match(/https?:\\/\\/[^\\s]+/)
              return url_match[0] if url_match
            end
            
            # Check Results
            if data['Results'] && data['Results'].any?
              first_result = data['Results'].first
              return first_result['FirstURL'] if first_result['FirstURL']
            end
          end
          
          nil
        rescue => e
          STDERR.puts "Search error: \#{e.message}"
          nil
        end
        
        puts search_company_url(ARGV[0]) if ARGV[0]
      RUBY
      
      File.write(temp_script, script_content)
      File.chmod(0755, temp_script)
      
      result = `ruby "#{temp_script}" "#{company_name}" 2>/dev/null`.strip
      File.delete(temp_script) if File.exist?(temp_script)
      
      if result && !result.empty? && valid_url?(result)
        @logger.debug "Found URL via search: #{result}"
        return result
      end
      
    rescue StandardError => e
      @logger.error "Web search failed for #{company_name}: #{e.message}"
    end
    
    nil
  end

  def check_and_add_company(company_info)
    domain = extract_domain(company_info[:url])
    return unless domain

    @logger.debug "Checking if #{domain} exists in Attio"
    
    # Check if company exists in Attio
    result = `ruby "#{@attio_script}" "#{domain}" 2>/dev/null`
    
    if $?.success? && !result.strip.empty?
      @logger.info "Company #{company_info[:name]} (#{domain}) already exists in Attio"
      @companies_existing << company_info
    else
      @logger.info "Adding new company #{company_info[:name]} (#{domain}) to Attio"
      add_result = `ruby "#{@validate_script}" "#{domain}" 2>/dev/null`
      
      if $?.success?
        @logger.info "Successfully added #{company_info[:name]} to Attio"
        @companies_added << company_info
      else
        @logger.error "Failed to add #{company_info[:name]} to Attio"
      end
    end
  end

  def extract_domain(url)
    uri = URI.parse(url)
    uri.host
  rescue URI::InvalidURIError
    nil
  end

  def print_summary
    puts "\n" + "="*50
    puts "SUMMARY"
    puts "="*50
    puts "Total companies found: #{@companies_found.length}"
    puts "Companies added to Attio: #{@companies_added.length}"
    puts "Companies already in Attio: #{@companies_existing.length}"
    
    if @companies_added.any?
      puts "\nNEW COMPANIES ADDED:"
      @companies_added.each do |company|
        puts "- #{company[:name]} (#{company[:url]})"
      end
    end

    if @companies_existing.any?
      puts "\nEXISTING COMPANIES:"
      @companies_existing.each do |company|
        puts "- #{company[:name]} (#{company[:url]})"
      end
    end
  end
end

# CLI interface
if __FILE__ == $0
  options = {}
  
  OptionParser.new do |opts|
    opts.banner = "Usage: #{$0} [options] HN_URL"
    
    opts.on("-d", "--debug", "Enable debug logging") do
      options[:debug] = true
    end
    
    opts.on("-h", "--help", "Show this help message") do
      puts opts
      exit
    end
  end.parse!

  if ARGV.empty?
    puts "Error: Please provide a Hacker News URL"
    puts "Example: #{$0} https://news.ycombinator.com/item?id=45093192"
    exit 1
  end

  extractor = HNCompanyExtractor.new(options)
  extractor.extract_companies_from_url(ARGV.first)
end