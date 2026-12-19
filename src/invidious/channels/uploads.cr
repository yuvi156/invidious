# InnerTube exposes separate timelines for uploads, live streams and Shorts.
# Continuation tokens are only valid for the tab that produced them.
class Invidious::Channels::Uploads
  TABS = {"videos", "streams", "shorts"}

  def self.for_channel(channel : AboutChannel)
    new(channel.tabs) do |tab, token|
      case tab
      when "videos"  then Invidious::Channel::Tabs.get_videos(channel, continuation: token)
      when "streams" then Invidious::Channel::Tabs.get_livestreams(channel, continuation: token)
      when "shorts"  then Invidious::Channel::Tabs.get_shorts(channel, continuation: token)
      else                raise ArgumentError.new("Unknown channel tab: #{tab}")
      end
    end
  end

  def initialize(@tabs : Array(String), &@fetch : String, String? -> {Array(SearchItem), String?})
  end

  # Shorts can have a placeholder Unix epoch for both dates. Use the
  # first observation until a precise publication time arrives via PubSub.
  def self.normalize(video : SearchVideo, observed : Time)
    video.published = observed if video.published == Time.unix(0)
    video.premiere_timestamp = nil if video.premiere_timestamp == Time.unix(0)
    video
  end

  def recent(&stored : Array(String) -> Hash(String, Time))
    videos = [] of SearchVideo
    each_page(false) { |page| videos.concat(page) }
    # Shorts without dates all look brand new on first observation. Keep
    # space for dated uploads in a mixed feed, filling unused slots with Shorts.
    undated, dated = videos.partition { |v| v.published == Time.unix(0) }
    videos = dated + undated.first(Math.max(5, 15 - dated.size))
    observed = Time.utc
    dates = stored.call(videos.map(&.id))
    videos.map! do |video|
      video = Uploads.normalize(video, observed)
      video.published = dates[video.id]? || video.published
      video
    end
    videos.sort_by! { |v| -v.published.to_unix_ms }.first(15)
  end

  def each_page(full_refresh : Bool, &)
    seen = Set(String).new
    TABS.each do |tab|
      next unless @tabs.includes?(tab)
      tokens = Set(String).new
      token = nil
      loop do
        items, token = @fetch.call(tab, token)
        videos = items.select(SearchVideo).select { |v| !v.id.empty? && seen.add?(v.id) }
        # Bound ordinary refreshes to the recent window on each timeline.
        videos = videos.first(15) unless full_refresh
        yield videos unless videos.empty?
        break unless full_refresh && token && !token.empty? && tokens.add?(token)
        sleep 500.milliseconds
      end
    end
  end
end
