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
    @limit = options[:limit] || nil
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

    # Process each job post (with optional limit for testing)
    posts_to_process = @limit ? job_posts.first(@limit) : job_posts
    posts_to_process.each_with_index do |post, index|
      @logger.debug "Processing post #{index + 1}/#{posts_to_process.length}"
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
    # Look for URLs in various formats, prioritizing likely company websites
    url_patterns = [
      /https?:\/\/(?:www\.)?[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]*\.[a-zA-Z]{2,}(?:\/[^\s<>"{}|\\^`\[\]]*)?/,
      /www\.[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]*\.[a-zA-Z]{2,}(?:\/[^\s<>"{}|\\^`\[\]]*)?/,
      /[a-zA-Z0-9][a-zA-Z0-9-]*[a-zA-Z0-9]*\.[a-zA-Z]{2,}(?:\/[^\s<>"{}|\\^`\[\]]*)?/
    ]

    found_urls = []
    
    url_patterns.each do |pattern|
      text.scan(pattern).each do |match|
        url = match.is_a?(Array) ? match[0] : match
        # Clean up common URL artifacts
        url = url.gsub(/[.,;!?]+$/, '') # Remove trailing punctuation
        url = "https://#{url}" unless url.start_with?('http')
        
        if valid_company_url?(url)
          found_urls << url
        end
      end
    end
    
    # Return the most likely company URL
    return find_best_company_url_from_list(found_urls) if found_urls.any?
    
    nil
  end

  def valid_company_url?(url)
    begin
      uri = URI.parse(url)
      return false unless uri.host && uri.host.include?('.')
      
      host = uri.host.downcase
      
      # Filter out file extensions
      return false if host.match?(/\.(png|jpg|jpeg|gif|pdf|doc|docx)$/i)
      
      # Filter out common non-company domains
      blacklisted_domains = [
        'linkedin.com', 'github.com', 'youtube.com', 'twitter.com', 'x.com',
        'facebook.com', 'instagram.com', 'tiktok.com', 'reddit.com',
        'wikipedia.org', 'medium.com', 'substack.com', 'google.com',
        'microsoft.com', 'apple.com', 'amazon.com', 'cloudflare.com',
        'googleapis.com', 'gstatic.com', 'bootstrapcdn.com', 'jquery.com',
        'fontawesome.com', 'fonts.googleapis.com', 'cdnjs.cloudflare.com',
        'unpkg.com', 'jsdelivr.net', 'node.js', 'reactjs.org', 'vuejs.org',
        'angular.io', 'nextjs.org', 'asp.net', 'dotnet.microsoft.com',
        'stackoverflow.com', 'stackexchange.com', 'serverfault.com',
        'glassdoor.com', 'indeed.com', 'monster.com', 'ziprecruiter.com',
        'crunchbase.com', 'angellist.com', 'angel.co', 'producthunt.com',
        'techcrunch.com', 'venturebeat.com', 'wired.com', 'theverge.com'
      ]
      
      # Check if domain or subdomain matches blacklist
      return false if blacklisted_domains.any? { |bl| host.include?(bl) }
      
      # Filter out job board domains
      job_boards = [
        'greenhouse.io', 'lever.co', 'workday.com', 'jobvite.com',
        'smartrecruiters.com', 'bamboohr.com', 'workable.com',
        'ashbyhq.com', 'rippling.com', 'personio.com', 'recruitee.com',
        'ycombinator.com', 'workatastartup.com'
      ]
      
      return false if job_boards.any? { |jb| host.include?(jb) }
      
      # Prefer certain TLDs for startups
      preferred_tlds = ['.com', '.io', '.ai', '.co', '.net', '.org', '.dev']
      return false unless preferred_tlds.any? { |tld| host.end_with?(tld) }
      
      true
    rescue URI::InvalidURIError
      false
    end
  end

  def find_best_company_url_from_list(urls)
    return urls.first if urls.length == 1
    
    # Score URLs and return the best one
    scored = urls.map do |url|
      score = 0
      domain = extract_domain(url)
      next unless domain
      
      # Prefer .com domains
      score += 3 if domain.end_with?('.com')
      
      # Prefer shorter domains (likely main company site)
      score += (30 - domain.length) / 5 if domain.length < 30
      
      # Prefer domains without subdomains
      score += 2 unless domain.count('.') > 1
      
      [url, score]
    end.compact
    
    best = scored.max_by { |_, score| score }
    best ? best[0] : urls.first
  end

  def search_for_company_url(company_name)
    @logger.debug "Searching for URL for company: #{company_name}"
    
    begin
      # Try focused search strategies for speed
      strategies = [
        "#{company_name} startup",
        "#{company_name} company website"
      ]
      
      strategies.each do |query|
        @logger.debug "Trying search query: #{query}"
        
        # Use DuckDuckGo HTML search (more reliable than API)
        encoded_query = URI.encode_www_form_component(query)
        search_url = "https://html.duckduckgo.com/html/?q=#{encoded_query}"
        
        uri = URI(search_url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = 10
        http.read_timeout = 10
        
        request = Net::HTTP::Get.new(uri)
        request['User-Agent'] = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36'
        
        response = http.request(request)
        
        if response.code == '200'
          # Extract URLs from search results
          urls = extract_urls_from_html(response.body, company_name)
          
          # Find the most relevant URL
          url = find_best_company_url(urls, company_name)
          if url
            @logger.debug "Found URL via search: #{url}"
            return url
          end
        end
        
        # Small delay between searches to be respectful
        sleep(0.2)
      end
      
    rescue StandardError => e
      @logger.error "Web search failed for #{company_name}: #{e.message}"
    end
    
    nil
  end

  def extract_urls_from_html(html, company_name)
    urls = []
    
    # Look for URLs in href attributes
    html.scan(/href=['"]([^'"]+)['"]/).each do |match|
      url = match[0]
      next unless url.start_with?('http')
      next if url.include?('duckduckgo.com')
      next if url.include?('google.com')
      next if url.include?('facebook.com')
      next if url.include?('twitter.com')
      next if url.include?('linkedin.com/in/')
      
      urls << url
    end
    
    urls.uniq
  end

  def find_best_company_url(urls, company_name)
    return nil if urls.empty?
    
    company_slug = company_name.downcase.gsub(/[^a-z0-9]/, '')
    
    # Score URLs based on relevance
    scored_urls = urls.map do |url|
      score = 0
      domain = extract_domain(url)
      next unless domain
      
      domain_clean = domain.gsub('www.', '').downcase
      
      # Higher score for company name in domain
      if domain_clean.include?(company_slug)
        score += 10
      end
      
      # Prefer common startup domains
      if domain_clean.end_with?('.com', '.io', '.ai', '.co', '.net')
        score += 5
      end
      
      # Avoid certain domains
      blacklisted = ['linkedin.com', 'crunchbase.com', 'github.com', 'youtube.com', 
                     'wikipedia.org', 'angel.co', 'glassdoor.com']
      if blacklisted.any? { |bl| domain_clean.include?(bl) }
        score -= 5
      end
      
      # Prefer shorter domains (likely to be main company site)
      score += (50 - domain_clean.length) / 10 if domain_clean.length < 50
      
      [url, score]
    end.compact
    
    # Return highest scoring URL
    best = scored_urls.max_by { |_, score| score }
    best ? best[0] : nil
  end

  def check_and_add_company(company_info)
    domain = extract_domain(company_info[:url])
    return unless domain

    @logger.debug "Checking if #{domain} exists in Attio"
    
    # Check if company exists in Attio
    result = `ruby "#{@attio_script}" "#{domain}" 2>&1`
    exit_status = $?.exitstatus
    
    @logger.debug "Attio check result for #{domain}: exit=#{exit_status}, output='#{result.strip}'"
    
    # If exit status is 0 and we got meaningful output, company exists
    if exit_status == 0 && !result.strip.empty? && !result.include?('not found') && !result.include?('No company found')
      @logger.info "Company #{company_info[:name]} (#{domain}) already exists in Attio"
      @companies_existing << company_info
    else
      @logger.info "Company #{company_info[:name]} (#{domain}) not found in Attio - adding now"
      
      # Add company to Attio
      add_result = `ruby "#{@validate_script}" "#{domain}" 2>&1`
      add_exit_status = $?.exitstatus
      
      @logger.debug "Add result for #{domain}: exit=#{add_exit_status}, output='#{add_result.strip}'"
      
      if add_exit_status == 0 && !add_result.include?('Error') && !add_result.include?('Failed')
        @logger.info "✅ Successfully added #{company_info[:name]} to Attio"
        @companies_added << company_info
        
        # Wait a moment for the addition to propagate
        sleep(2)
      else
        @logger.error "❌ Failed to add #{company_info[:name]} to Attio: #{add_result.strip}"
        
        # Still track as found even if addition failed
        company_info[:addition_failed] = true
        @companies_found << company_info unless @companies_found.include?(company_info)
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
    
    opts.on("-l", "--limit N", Integer, "Limit number of posts to process (for testing)") do |n|
      options[:limit] = n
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